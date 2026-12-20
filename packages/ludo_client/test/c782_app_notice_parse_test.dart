// Proof of docs/PROTOCOL.md section 48.3 on the client side, written from the
// section and order 782's pinned interface, not from app_notice.dart.
//
// `lib/src/app_notice.dart` does not exist until order 782's client half
// lands, so this file does not compile before then. That is expected.
//
// Two groups:
//   - parseAppNoticeBody: pure, every shape the section allows and every
//     shape it does not;
//   - fetchAppNotice: against a real dart:io HttpServer on a loopback port,
//     one case per way the route can fail. Each failure must come back as
//     null, never as a throw.
//
// Waits are on the server's own request count or on a completer, never on a
// fixed sleep. The slow-server case compares against the timeout it passed.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/app_notice.dart';

const String _file = 'c782_app_notice_parse_test.dart';

String _rerun(String name) =>
    'rerun: cd packages/ludo_client && flutter test test/$_file '
    "--plain-name '$name'";

Map<String, Object?> _good({
  bool maintenance = false,
  bool chat = true,
  bool matching = true,
  bool computer = true,
  Object? announcement,
}) => <String, Object?>{
  'maintenance': maintenance,
  'chat': chat,
  'matching': matching,
  'computer': computer,
  'announcement': announcement,
};

String _json(Map<String, Object?> m) => jsonEncode(m);

void _expectNull(String body, String scenario) {
  AppNotice? got;
  Object? thrown;
  try {
    got = parseAppNoticeBody(body);
  } catch (e) {
    thrown = e;
  }
  expect(
    thrown,
    isNull,
    reason:
        'scenario "$scenario": parseAppNoticeBody must never throw, it threw '
        '$thrown on body $body. ${_rerun(scenario)}',
  );
  expect(
    got,
    isNull,
    reason:
        'scenario "$scenario": expected null for body $body, got $got. '
        '${_rerun(scenario)}',
  );
}

void main() {
  group('constants and value types', () {
    test('kAppNoticeTimeout is five seconds', () {
      expect(
        kAppNoticeTimeout,
        const Duration(seconds: 5),
        reason: 'order 782 pins kAppNoticeTimeout at 5 s',
      );
    });

    test('defaults are everything on, maintenance off, no announcement', () {
      expect(AppNotice.defaults.maintenance, isFalse);
      expect(AppNotice.defaults.chat, isTrue);
      expect(AppNotice.defaults.matching, isTrue);
      expect(AppNotice.defaults.computer, isTrue);
      expect(AppNotice.defaults.announcement, isNull);
    });

    test('AppNotice equality and hashCode are by value', () {
      const AppNotice a = AppNotice(
        maintenance: true,
        chat: false,
        matching: true,
        computer: false,
        announcement: AppNoticeAnnouncement(en: 'x', ar: 'y', until: 5),
      );
      const AppNotice b = AppNotice(
        maintenance: true,
        chat: false,
        matching: true,
        computer: false,
        announcement: AppNoticeAnnouncement(en: 'x', ar: 'y', until: 5),
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a == AppNotice.defaults, isFalse);
      for (final AppNotice other in <AppNotice>[
        const AppNotice(
          maintenance: false,
          chat: false,
          matching: true,
          computer: false,
          announcement: AppNoticeAnnouncement(en: 'x', ar: 'y', until: 5),
        ),
        const AppNotice(
          maintenance: true,
          chat: false,
          matching: true,
          computer: false,
          announcement: AppNoticeAnnouncement(en: 'x', ar: 'y', until: 6),
        ),
        const AppNotice(
          maintenance: true,
          chat: false,
          matching: true,
          computer: false,
        ),
      ]) {
        expect(a == other, isFalse, reason: '$a must differ from $other');
      }
    });

    test('AppNoticeAnnouncement equality and hashCode are by value', () {
      const AppNoticeAnnouncement a = AppNoticeAnnouncement(
        en: 'one',
        ar: 'اثنين',
      );
      const AppNoticeAnnouncement b = AppNoticeAnnouncement(
        en: 'one',
        ar: 'اثنين',
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a == const AppNoticeAnnouncement(en: 'one', ar: 'ثلاثة'), isFalse);
      expect(a == const AppNoticeAnnouncement(en: 'two', ar: 'اثنين'), isFalse);
      expect(
        a == const AppNoticeAnnouncement(en: 'one', ar: 'اثنين', until: 1),
        isFalse,
      );
    });
  });

  group('parseAppNoticeBody accepts', () {
    test('the defaults body of section 48.3', () {
      final AppNotice? n = parseAppNoticeBody(
        '{"maintenance":false,"chat":true,"matching":true,"computer":true,'
        '"announcement":null}',
      );
      expect(
        n,
        AppNotice.defaults,
        reason: 'the exact example of 48.3 must parse to the defaults',
      );
    });

    for (final String key in <String>[
      'maintenance',
      'chat',
      'matching',
      'computer',
    ]) {
      test('every key flipped alone: $key', () {
        final Map<String, Object?> m = _good();
        m[key] = !(m[key]! as bool);
        final AppNotice? n = parseAppNoticeBody(_json(m));
        expect(n, isNotNull, reason: 'body ${_json(m)} must parse');
        final Map<String, bool> read = <String, bool>{
          'maintenance': n!.maintenance,
          'chat': n.chat,
          'matching': n.matching,
          'computer': n.computer,
        };
        for (final MapEntry<String, bool> e in read.entries) {
          expect(
            e.value,
            m[e.key],
            reason: 'scenario "flip $key": field ${e.key} read wrongly',
          );
        }
      });
    }

    test('all four flipped at once', () {
      final AppNotice? n = parseAppNoticeBody(
        _json(
          _good(
            maintenance: true,
            chat: false,
            matching: false,
            computer: false,
          ),
        ),
      );
      expect(
        n,
        const AppNotice(
          maintenance: true,
          chat: false,
          matching: false,
          computer: false,
        ),
      );
    });

    test('announcement with an until', () {
      final AppNotice? n = parseAppNoticeBody(
        _json(
          _good(
            announcement: <String, Object?>{
              'en': 'Server work at noon',
              'ar': 'صيانة عند الظهر',
              'until': 1798000000000,
            },
          ),
        ),
      );
      expect(
        n?.announcement,
        const AppNoticeAnnouncement(
          en: 'Server work at noon',
          ar: 'صيانة عند الظهر',
          until: 1798000000000,
        ),
      );
    });

    test('announcement with a null until', () {
      final AppNotice? n = parseAppNoticeBody(
        _json(
          _good(
            announcement: <String, Object?>{
              'en': 'Hello',
              'ar': 'اهلا',
              'until': null,
            },
          ),
        ),
      );
      expect(
        n?.announcement,
        const AppNoticeAnnouncement(en: 'Hello', ar: 'اهلا'),
      );
      expect(n!.announcement!.until, isNull);
    });

    test(
      'unknown extra keys are ignored, at top level and in announcement',
      () {
        final Map<String, Object?> m = _good(
          announcement: <String, Object?>{
            'en': 'Hello',
            'ar': 'اهلا',
            'until': null,
            'tone': 'calm',
          },
        )..['future_switch'] = true;
        final AppNotice? n = parseAppNoticeBody(_json(m));
        expect(
          n,
          const AppNotice(
            maintenance: false,
            chat: true,
            matching: true,
            computer: true,
            announcement: AppNoticeAnnouncement(en: 'Hello', ar: 'اهلا'),
          ),
          reason: 'extra keys must not change the read, body ${_json(m)}',
        );
      },
    );

    test('surrounding whitespace in the JSON text is fine', () {
      expect(
        parseAppNoticeBody('  \n${_json(_good())}\n  '),
        AppNotice.defaults,
      );
    });
  });

  group('parseAppNoticeBody answers null', () {
    for (final String key in <String>[
      'maintenance',
      'chat',
      'matching',
      'computer',
    ]) {
      test('missing key $key', () {
        final Map<String, Object?> m = _good()..remove(key);
        _expectNull(_json(m), 'missing key $key');
      });

      test('key $key null', () {
        final Map<String, Object?> m = _good()..[key] = null;
        _expectNull(_json(m), 'key $key null');
      });

      for (final (String label, Object? value) in <(String, Object?)>[
        ('string true', 'true'),
        ('number 1', 1),
        ('number 0', 0),
        ('list', <Object?>[true]),
        ('object', <String, Object?>{}),
      ]) {
        test('key $key wrong type $label', () {
          final Map<String, Object?> m = _good()..[key] = value;
          _expectNull(_json(m), 'key $key wrong type $label');
        });
      }
    }

    for (final (String label, Object? value) in <(String, Object?)>[
      ('a string', 'soon'),
      ('a number', 3),
      ('a bool', true),
      ('a list', <Object?>[]),
    ]) {
      test('announcement is $label', () {
        _expectNull(
          _json(_good(announcement: value)),
          'announcement is $label',
        );
      });
    }

    for (final (String label, Map<String, Object?> a)
        in <(String, Map<String, Object?>)>[
          ('en missing', <String, Object?>{'ar': 'x', 'until': null}),
          ('ar missing', <String, Object?>{'en': 'x', 'until': null}),
          ('en a number', <String, Object?>{'en': 1, 'ar': 'x', 'until': null}),
          ('ar null', <String, Object?>{'en': 'x', 'ar': null, 'until': null}),
          (
            'until a string',
            <String, Object?>{'en': 'x', 'ar': 'y', 'until': '5'},
          ),
          (
            'until a float',
            <String, Object?>{'en': 'x', 'ar': 'y', 'until': 1.5},
          ),
          (
            'until a bool',
            <String, Object?>{'en': 'x', 'ar': 'y', 'until': true},
          ),
          ('empty en', <String, Object?>{'en': '', 'ar': 'x', 'until': null}),
          ('empty ar', <String, Object?>{'en': 'x', 'ar': '', 'until': null}),
          (
            'blank en',
            <String, Object?>{'en': ' \t ', 'ar': 'x', 'until': null},
          ),
          (
            'blank ar',
            <String, Object?>{'en': 'x', 'ar': '   ', 'until': null},
          ),
        ]) {
      test('announcement with $label makes the whole answer null', () {
        _expectNull(_json(_good(announcement: a)), 'announcement $label');
      });
    }

    for (final (String label, String body) in <(String, String)>[
      ('empty string', ''),
      ('whitespace only', '   '),
      ('bad json truncated', '{"maintenance":false,"chat":'),
      ('bad json not json', 'maintenance=off'),
      ('json null', 'null'),
      ('json true', 'true'),
      ('json number', '42'),
      ('json string', '"hello"'),
      ('json array', '[]'),
      ('json array of the object', '[{"maintenance":false}]'),
      ('empty object', '{}'),
      ('html error page', '<html><body>502 Bad Gateway</body></html>'),
    ]) {
      test('body is $label', () {
        _expectNull(body, 'body is $label');
      });
    }
  });

  group('fetchAppNotice', () {
    late HttpServer server;
    late Uri origin;
    late List<String> requests;
    late List<Completer<void>> held;

    Future<void> serve(
      FutureOr<void> Function(HttpRequest request) handler,
    ) async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      origin = Uri.parse('http://127.0.0.1:${server.port}');
      requests = <String>[];
      held = <Completer<void>>[];
      server.listen((HttpRequest request) async {
        requests.add('${request.method} ${request.uri}');
        await handler(request);
      });
    }

    tearDown(() async {
      for (final Completer<void> c in held) {
        if (!c.isCompleted) c.complete();
      }
      await server.close(force: true);
    });

    Future<void> answer(HttpRequest r, int status, String body) async {
      r.response.statusCode = status;
      r.response.headers.contentType = ContentType.json;
      r.response.headers.set('cache-control', 'no-store');
      r.response.write(body);
      await r.response.close();
    }

    test(
      '200 with a good body returns the notice and asks for /app-notice',
      () async {
        await serve(
          (HttpRequest r) => answer(
            r,
            200,
            _json(
              _good(
                maintenance: true,
                matching: false,
                announcement: <String, Object?>{
                  'en': 'Hello',
                  'ar': 'اهلا',
                  'until': 1798000000000,
                },
              ),
            ),
          ),
        );
        final AppNotice? got = await fetchAppNotice(origin: origin);
        expect(
          got,
          const AppNotice(
            maintenance: true,
            chat: true,
            matching: false,
            computer: true,
            announcement: AppNoticeAnnouncement(
              en: 'Hello',
              ar: 'اهلا',
              until: 1798000000000,
            ),
          ),
          reason: 'a 200 with a good body must parse. requests: $requests',
        );
        expect(
          requests,
          hasLength(1),
          reason: 'expected exactly one request, saw $requests',
        );
        expect(
          requests.single,
          startsWith('GET /app-notice'),
          reason: 'expected GET /app-notice, saw $requests',
        );
      },
    );

    test('200 with the defaults body returns the defaults', () async {
      await serve((HttpRequest r) => answer(r, 200, _json(_good())));
      expect(await fetchAppNotice(origin: origin), AppNotice.defaults);
    });

    for (final (String label, int status, String body)
        in <(String, int, String)>[
          ('200 with a bad body', 200, 'not json'),
          ('200 with a body missing a key', 200, '{"maintenance":false}'),
          ('200 with an empty body', 200, ''),
          ('200 with an empty en announcement', 200, '__EMPTY_EN__'),
          ('204', 204, ''),
          ('301', 301, ''),
          ('404', 404, 'no such route'),
          ('404 with a good body', 404, '__GOOD__'),
          ('405', 405, ''),
          ('500', 500, 'boom'),
          ('500 with a good body', 500, '__GOOD__'),
          ('503', 503, 'draining'),
        ]) {
      test('$label returns null and does not throw', () async {
        final String payload = switch (body) {
          '__GOOD__' => _json(_good(maintenance: true)),
          '__EMPTY_EN__' => _json(
            _good(
              announcement: <String, Object?>{
                'en': '  ',
                'ar': 'x',
                'until': null,
              },
            ),
          ),
          _ => body,
        };
        await serve((HttpRequest r) => answer(r, status, payload));
        AppNotice? got = AppNotice.defaults;
        Object? thrown;
        try {
          got = await fetchAppNotice(origin: origin);
        } catch (e) {
          thrown = e;
        }
        expect(
          thrown,
          isNull,
          reason: 'scenario "$label": fetchAppNotice threw $thrown',
        );
        expect(
          got,
          isNull,
          reason:
              'scenario "$label": expected null, got $got. '
              '${_rerun('$label returns null and does not throw')}',
        );
      });
    }

    test('a server that never answers: null once the timeout passes', () async {
      await serve((HttpRequest r) async {
        final Completer<void> c = Completer<void>();
        held.add(c);
        await c.future;
      });
      const Duration timeout = Duration(milliseconds: 300);
      final Stopwatch watch = Stopwatch()..start();
      AppNotice? got = AppNotice.defaults;
      Object? thrown;
      try {
        got = await fetchAppNotice(origin: origin, timeout: timeout);
      } catch (e) {
        thrown = e;
      }
      watch.stop();
      expect(thrown, isNull, reason: 'a timeout must not throw, threw $thrown');
      expect(got, isNull, reason: 'a timeout must answer null, got $got');
      expect(
        requests,
        hasLength(1),
        reason: 'the request must have reached the server, saw $requests',
      );
      expect(
        watch.elapsed,
        greaterThanOrEqualTo(timeout),
        reason: 'returned in ${watch.elapsed}, before the $timeout timeout',
      );
      expect(
        watch.elapsed,
        lessThan(const Duration(seconds: 4)),
        reason:
            'returned in ${watch.elapsed}; the $timeout timeout was not '
            'honoured (the default is 5 s)',
      );
    });

    test(
      'headers sent but the body never finishes: null after the timeout',
      () async {
        await serve((HttpRequest r) async {
          r.response.statusCode = 200;
          r.response.headers.contentType = ContentType.json;
          r.response.write('{"maintenance":');
          await r.response.flush();
          final Completer<void> c = Completer<void>();
          held.add(c);
          await c.future;
        });
        const Duration timeout = Duration(milliseconds: 300);
        final AppNotice? got = await fetchAppNotice(
          origin: origin,
          timeout: timeout,
        );
        expect(
          got,
          isNull,
          reason: 'a stalled body must answer null, got $got',
        );
      },
    );

    test('a server that drops the connection returns null', () async {
      await serve((HttpRequest r) async {
        final Socket s = await r.response.detachSocket();
        s.destroy();
      });
      expect(await fetchAppNotice(origin: origin), isNull);
    });

    test('a closed port returns null and does not throw', () async {
      final HttpServer probe = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final Uri dead = Uri.parse('http://127.0.0.1:${probe.port}');
      await probe.close(force: true);
      // The tearDown needs a server to close.
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      held = <Completer<void>>[];
      Object? thrown;
      AppNotice? got = AppNotice.defaults;
      try {
        got = await fetchAppNotice(
          origin: dead,
          timeout: const Duration(seconds: 3),
        );
      } catch (e) {
        thrown = e;
      }
      expect(thrown, isNull, reason: 'a closed port must not throw: $thrown');
      expect(got, isNull, reason: 'a closed port must answer null, got $got');
    });

    test('an unresolvable host returns null and does not throw', () async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      held = <Completer<void>>[];
      Object? thrown;
      AppNotice? got = AppNotice.defaults;
      try {
        got = await fetchAppNotice(
          origin: Uri.parse('http://c782-no-such-host.invalid'),
          timeout: const Duration(seconds: 3),
        );
      } catch (e) {
        thrown = e;
      }
      expect(thrown, isNull, reason: 'a bad host must not throw: $thrown');
      expect(got, isNull, reason: 'a bad host must answer null, got $got');
    });

    test('two answers in a row are each read fresh', () async {
      int n = 0;
      await serve((HttpRequest r) async {
        n += 1;
        await answer(r, 200, _json(_good(maintenance: n == 2)));
      });
      final AppNotice? first = await fetchAppNotice(origin: origin);
      final AppNotice? second = await fetchAppNotice(origin: origin);
      expect(first?.maintenance, isFalse, reason: 'first answer: $first');
      expect(second?.maintenance, isTrue, reason: 'second answer: $second');
    });
  });
}
