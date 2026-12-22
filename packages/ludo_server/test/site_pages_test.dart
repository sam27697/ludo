// The public information pages (lib/src/site_pages.dart): the home page,
// the questions page, their structured data and their wording.

import 'dart:convert';

import 'package:ludo_server/ludo_server.dart';
import 'package:test/test.dart';

/// docs/FAIRNESS.md section 0: casino and certainty vocabulary is banned
/// from public copy.
final RegExp _banned = RegExp(
  r'provably|absolute|odds|\bbet|wager|gambl|100 ?%',
  caseSensitive: false,
);

Object? _structuredData(String html) {
  final RegExpMatch? m = RegExp(
    r'<script type="application/ld\+json">(.*?)</script>',
    dotAll: true,
  ).firstMatch(html);
  expect(m, isNotNull, reason: 'no JSON-LD block');
  return jsonDecode(m!.group(1)!);
}

String _withoutStyle(String html) =>
    html.replaceAll(RegExp(r'<style\b[^>]*>.*?</style>', dotAll: true), ' ');

void main() {
  for (final String lang in <String>['en', 'ar']) {
    group('$lang', () {
      final String home = buildSiteHomeHtml(language: lang);
      final String faq = buildSiteFaqHtml(language: lang);

      test('both pages name the site icon and the share image', () {
        for (final String html in <String>[home, faq]) {
          expect(html, contains('<link rel="icon" href="/favicon.ico"'));
          expect(html, contains('<link rel="icon" href="/icon-192.png"'));
          expect(
            html,
            contains('<meta property="og:image" '
                'content="https://provefair.app/share.jpg">'),
          );
        }
      });

      test('home carries MobileApplication data linking Play and source', () {
        final Map<String, Object?> data =
            _structuredData(home)! as Map<String, Object?>;
        expect(data['@type'], 'MobileApplication');
        expect(data['name'], 'ProveFair Ludo');
        expect(data['operatingSystem'], 'Android');
        expect(data['sameAs'], contains('https://github.com/sam27697/ludo'));
        expect(
          data['installUrl'],
          'https://play.google.com/store/apps/details?id=app.fayad.ludo',
        );
      });

      test(
          'both pages name the exact Play app, so no other Ludo app is '
          'taken for this one', () {
        final Map<String, Object?> app =
            _structuredData(home)! as Map<String, Object?>;
        final Map<String, Object?> about = (_structuredData(faq)!
            as Map<String, Object?>)['about']! as Map<String, Object?>;
        for (final Map<String, Object?> data in <Map<String, Object?>>[
          app,
          about,
        ]) {
          expect(data['@type'], 'MobileApplication');
          expect(data['identifier'], 'app.fayad.ludo');
          expect(data['alternateName'], playTitles);
          expect(data['sameAs'], contains(playStoreUrl));
          final Map<String, Object?> publisher =
              data['publisher']! as Map<String, Object?>;
          expect(publisher['name'], 'SAM_FD');
          expect(publisher['url'],
              'https://play.google.com/store/apps/developer?id=SAM_FD');
        }
        for (final String page in <String>[home, faq]) {
          expect(page, contains('<p id="official">'));
          expect(page, contains('app.fayad.ludo'));
          expect(page, contains('SAM_FD'));
          expect(page, contains('href="$playStoreUrl"'));
        }
        expect(
          siteQuestions(lang).any((SiteQuestion q) =>
              q.answer.contains(playStoreUrl) &&
              q.answer.contains('app.fayad.ludo')),
          isTrue,
        );
      });

      test('faq carries FAQPage data equal to the visible questions', () {
        final Map<String, Object?> data =
            _structuredData(faq)! as Map<String, Object?>;
        expect(data['@type'], 'FAQPage');
        final List<Object?> entities = data['mainEntity']! as List<Object?>;
        final List<SiteQuestion> questions = siteQuestions(lang);
        expect(entities.length, questions.length);
        for (int i = 0; i < questions.length; i++) {
          final Map<String, Object?> e = entities[i]! as Map<String, Object?>;
          expect(e['name'], questions[i].question);
          expect(
            (e['acceptedAnswer']! as Map<String, Object?>)['text'],
            questions[i].answer,
          );
          expect(
              faq,
              contains(const HtmlEscape(HtmlEscapeMode.element)
                  .convert(questions[i].question)));
        }
      });

      test('both pages name their canonical URL and both languages', () {
        expect(
            home,
            contains('<link rel="canonical" href="'
                '${lang == 'ar' ? 'https://provefair.app/?lang=ar' : 'https://provefair.app/'}">'));
        expect(
            faq,
            contains('<link rel="canonical" href="'
                '${lang == 'ar' ? 'https://provefair.app/faq?lang=ar' : 'https://provefair.app/faq'}">'));
        for (final String page in <String>[home, faq]) {
          expect(page, contains('hreflang="en"'));
          expect(page, contains('hreflang="ar"'));
          expect(page, contains('hreflang="x-default"'));
          expect(page, contains('<meta name="description" content="'));
        }
      });

      test('no casino or certainty wording on either page', () {
        for (final String page in <String>[home, faq]) {
          expect(_banned.firstMatch(_withoutStyle(page))?.group(0), isNull);
        }
      });

      test('the only script element is the JSON-LD data block', () {
        for (final String page in <String>[home, faq]) {
          expect(
            '<script'.allMatches(page.toLowerCase()).length,
            1,
          );
          expect(page, contains('<script type="application/ld+json">'));
        }
      });
    });
  }

  test('llms.txt holds no casino or certainty wording', () {
    expect(_banned.firstMatch(llmsTxt), isNull);
  });

  test('llms.txt names the official app by link, package id and developer', () {
    expect(llmsTxt, contains('## Official app'));
    expect(llmsTxt, contains('- Google Play: $playStoreUrl'));
    expect(llmsTxt, contains('- Package id: app.fayad.ludo'));
    expect(llmsTxt, contains('SAM_FD'));
    for (final String title in playTitles) {
      expect(llmsTxt, contains(title));
    }
  });

  test('the sitemap lists /privacy at its canonical address', () {
    expect(sitemapXml, contains('<loc>https://provefair.app/privacy</loc>'));
    expect(sitemapXml, isNot(contains('privacy?lang=en')));
  });
}
