// Order 789 (X311): the room link page offers no code. The link id is not a
// room code: the app's join field takes at most six symbols and refuses it,
// so the page must not show it, label it or offer to copy it. A friend
// without the app is told to install it and open the same link again.
//
// Deterministic. Reproduce with:
//   cd packages/ludo_server && dart test test/c789_link_page_no_code_test.dart

import 'dart:io';
import 'dart:math';

import 'package:ludo_server/ludo_server.dart';
import 'package:ludo_server/src/link_pages.dart';
import 'package:test/test.dart';

const String _linkId = 'tqhgp7-jkm7pz';

const Map<String, String> _heading = <String, String>{
  'en': 'Join room',
  'ar': 'انضم إلى الغرفة',
};

/// The public page's way back into the room after an install.
const Map<String, String> _openLinkAgain = <String, String>{
  'en': 'New to ProveFair Ludo? Install it, then open this link again.',
  'ar': 'جديد على ProveFair Ludo؟ ثبّته، ثم افتح هذا الرابط مرة ثانية.',
};

/// The closed-test page's way back: the same page's Open button.
const Map<String, String> _comeBack = <String, String>{
  'en': 'Then come back here and tap Open in ProveFair Ludo.',
  'ar': 'ثم ارجع إلى هنا واضغط «افتح في ProveFair Ludo».',
};

/// Words that offer, label or ask for a code, per language.
const Map<String, List<String>> _codeWords = <String, List<String>>{
  'en': <String>['code', 'copy', 'copied', 'type '],
  'ar': <String>['رمز', 'الرمز', 'كود', 'انسخ', 'النسخ', 'اكتب'],
};

/// Everything a person can read or hear: the text of the document, `<title>`
/// included, without the stylesheet, scripts and tags.
String _visible(String html) => html
    .replaceAll(RegExp(r'<style\b.*?</style>', dotAll: true), ' ')
    .replaceAll(RegExp(r'<script\b.*?</script>', dotAll: true), ' ')
    .replaceAll(RegExp(r'<[^>]*>'), ' ')
    .replaceAll('&#39;', "'")
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

String? _href(String html, String id) =>
    RegExp('<a id="$id"[^>]*href="([^"]*)"')
        .firstMatch(html)
        ?.group(1)
        ?.replaceAll('&amp;', '&');

void main() {
  for (final String lang in <String>['en', 'ar']) {
    for (final bool closedTest in <bool>[true, false]) {
      group('$lang, closedTest $closedTest:', () {
        final String html = buildRoomLandingPageHtml(
          _linkId,
          language: lang,
          closedTest: closedTest,
        );
        final String visible = _visible(html);

        test('the link id is only in the open-app href', () {
          expect(visible, isNot(contains(_linkId)));
          final String rest =
              html.replaceFirst(RegExp('<a id="open-app"[^>]*>'), '');
          expect(rest, isNot(contains(_linkId)),
              reason: 'no title, meta tag, attribute or text may carry it');
        });

        test('the heading and the title name no id', () {
          final String heading = _heading[lang]!;
          expect(html, contains('<h1>$heading</h1>'));
          expect(html, contains('<title>ProveFair Ludo - $heading</title>'));
        });

        test('there is no code label, code box, copy control or script', () {
          for (final String gone in <String>[
            'room-code',
            'copy-code',
            'data-copy',
            'data-copied',
            'class="label"',
            '<button',
            '<script',
          ]) {
            expect(html, isNot(contains(gone)));
          }
          for (final String word in _codeWords[lang]!) {
            expect(visible.toLowerCase(), isNot(contains(word)),
                reason: 'visible text: $visible');
          }
        });

        test('it says how to get back into the room after installing', () {
          expect(visible,
              contains(closedTest ? _comeBack[lang]! : _openLinkAgain[lang]!));
        });

        test('it still has the open-app button and the Play link', () {
          expect(
            _href(html, 'open-app'),
            buildOpenInAppUrl(_linkId, language: lang, closedTest: closedTest),
          );
          expect(_href(html, 'get-app'), playStoreListingUrl);
        });
      });
    }
  }

  group('a cached old page asking for /r/room.js', () {
    late WireServer server;
    late HttpClient client;

    setUpAll(() async {
      final FakeClock clock = FakeClock(DateTime.utc(2026, 12, 23));
      server = WireServer(
        registry: RoomRegistry(clock: clock, secure: Random.secure()),
        rateLimiter: RateLimiter(clock: clock),
        clock: clock,
      );
      await server.start(address: InternetAddress.loopbackIPv4, port: 0);
      client = HttpClient();
    });

    tearDownAll(() async {
      client.close(force: true);
      await server.close();
    });

    for (final String method in <String>['GET', 'HEAD']) {
      test('$method gets a plain 404 that is not a script', () async {
        final HttpClientRequest request = await client.openUrl(
          method,
          Uri.parse('http://127.0.0.1:${server.port}/r/room.js'),
        );
        final HttpClientResponse response = await request.close();
        await response.drain<void>();
        expect(response.statusCode, 404);
        expect(response.headers.value('content-type'),
            isNot(contains('javascript')));
        expect(response.headers.value('x-content-type-options'), 'nosniff');
        expect(response.headers.value('cache-control'), 'no-store');
      });
    }
  });
}
