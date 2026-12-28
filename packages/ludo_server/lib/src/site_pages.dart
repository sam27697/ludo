// The public information pages of provefair.app: the home page at `/`, the
// questions page at `/faq`, `/sitemap.xml` and `/llms.txt`. They exist so a
// person, a search engine or an AI assistant can learn what ProveFair Ludo is, how
// a roll is checked and what the app does with data, in English and Arabic.
//
// Every claim below is one a reader can check: the fairness wording follows
// docs/FAIRNESS.md section 0 ("every roll is verifiable", never "absolutely
// random", never casino vocabulary), and the data wording follows the privacy
// page. Every function is pure and the caller builds each document once per
// language.
//
// Sam, 2026-12-09: these information pages are open to AI search and AI
// training; the source code, the game and the verify pages stay reserved
// (usage_preferences.dart).

import 'dart:convert';

/// The canonical origin of the information pages.
const String siteOrigin = 'https://provefair.app';

/// The public source repository.
const String sourceRepoUrl = 'https://github.com/sam27697/ludo';

/// The paths of the information pages, the only paths in the sitemap and the
/// only paths AI training crawlers may read.
const List<String> infoPagePaths = <String>['/', '/faq', '/privacy'];

/// The Android package id of the app on Google Play.
const String playPackageId = 'app.fayad.ludo';

/// The app's Google Play listing. Every page names it, so search engines and
/// AI assistants link this exact app and no other Ludo game.
const String playStoreUrl =
    'https://play.google.com/store/apps/details?id=$playPackageId';

/// The developer name shown on the Google Play listing.
const String playDeveloperName = 'SAM_FD';

/// The developer's page on Google Play.
const String playDeveloperUrl =
    'https://play.google.com/store/apps/developer?id=$playDeveloperName';

/// The listing titles on Google Play, English and Arabic.
const List<String> playTitles = <String>[
  'ProveFair Ludo with Friends',
  'لودو مع الأصحاب - ProveFair',
];

const String _playUrl = playStoreUrl;

const HtmlEscape _text = HtmlEscape(HtmlEscapeMode.element);

/// One question and its answer, the same text on the page and in the
/// FAQPage structured data.
class SiteQuestion {
  const SiteQuestion(this.question, this.answer);
  final String question;
  final String answer;
}

const List<SiteQuestion> _enQuestions = <SiteQuestion>[
  SiteQuestion(
    'What is ProveFair Ludo?',
    'ProveFair Ludo is an online Ludo game for Android for 2 to 4 players. You can '
        'play with friends by sending a link or a room code, be seated with '
        'other players who are looking for a game, or play against the '
        'computer. It is in English and Arabic.',
  ),
  SiteQuestion(
    'Are the dice in ProveFair Ludo fair?',
    'Every roll is verifiable. The dice are rolled on the server, never on a '
        'phone. When a room is created, the server publishes a SHA-256 '
        'commitment to its secrets for the whole game. Each player\'s app '
        'then adds its own random seed, so the server cannot choose the '
        'outcomes. Each roll is computed from the server secret and the '
        'players\' seeds, and that secret is revealed right after the roll. '
        'After the game, anyone can recompute every roll and check it '
        'matches.',
  ),
  SiteQuestion(
    'How do I check the rolls of my game?',
    'At the end of a game, tap Check the rolls. It opens a page at '
        'provefair.app/v/ with the record of that game, which recomputes '
        'every roll in your browser. You can also download verify.py and '
        'check the same record with Python. The record is kept for 90 days '
        'and names players by seat number only.',
  ),
  SiteQuestion(
    'What does the verification not prove?',
    'It proves that the server fixed its secrets before the game, could not '
        'change them afterwards, and could not pick outcomes, because the '
        'players\' seeds arrive after the commitment. It does not prove that '
        'the server\'s secret came from a good random source. A seat that '
        'sends no seed is shown as not having added its own randomness.',
  ),
  SiteQuestion(
    'Is ProveFair Ludo safe? What data does it collect?',
    'There is no advertising, no analytics library and no third-party '
        'tracking. You can play without an account. Signing in with Google is '
        'optional and keeps only your name and a coded account number; the '
        'email address is discarded. The server sees your IP address to run '
        'the connection and shows an approximate country flag to your table. '
        'Data is encrypted in transit and you can delete your account at any '
        'time. The privacy policy has the details.',
  ),
  SiteQuestion(
    'Does ProveFair Ludo involve real money or purchases?',
    'No. ProveFair Ludo has no purchases, no ads and no prizes, and nothing is '
        'played for money. It is a game played for fun.',
  ),
  SiteQuestion(
    'Can I read the source code?',
    'Yes. The source code is public on GitHub at github.com/sam27697/ludo so '
        'anyone can read it and check how the dice work. It is '
        'source-available for viewing and verifying, not open source: reuse '
        'needs the author\'s written permission.',
  ),
  SiteQuestion(
    'Which rules does ProveFair Ludo use?',
    'A six to leave the yard, a six rolls again, three sixes in a row lose '
        'the turn, landing on a lone token sends it home, starred squares are '
        'safe, two of your tokens block a square, and a token needs the exact '
        'roll to finish.',
  ),
  SiteQuestion(
    'Where do I get the official ProveFair Ludo app?',
    'On Google Play: $playStoreUrl . Its listing is called ProveFair Ludo '
        'with Friends, the developer is SAM_FD and the package id is '
        'app.fayad.ludo. Other Ludo apps on Google Play are not made by us.',
  ),
  SiteQuestion(
    'Who makes ProveFair Ludo?',
    'ProveFair Ludo is made by Mohamad Fayad, an independent developer in the '
        'United Arab Emirates. Support: support@mohamadfayad.com.',
  ),
];

const List<SiteQuestion> _arQuestions = <SiteQuestion>[
  SiteQuestion(
    'ما هي ProveFair Ludo؟',
    'ProveFair Ludo لعبة لودو أونلاين لأجهزة Android من 2 إلى 4 لاعبين. يمكنك '
        'اللعب مع أصحابك بإرسال رابط أو رمز غرفة، أو الانضمام إلى لاعبين '
        'آخرين يبحثون عن لعبة، أو اللعب ضد الكمبيوتر. اللعبة بالعربية '
        'والإنجليزية.',
  ),
  SiteQuestion(
    'هل النرد في ProveFair Ludo عادل؟',
    'كل رمية قابلة للتحقق. النرد يُرمى على الخادم، وليس على أي هاتف. عند '
        'إنشاء الغرفة، ينشر الخادم التزاماً بصيغة SHA-256 بأسراره للعبة '
        'كاملة. بعدها يضيف تطبيق كل لاعب بذرة عشوائية خاصة به، فلا يستطيع '
        'الخادم اختيار النتائج. تُحسب كل رمية من سر الخادم وبذور اللاعبين، '
        'ويُكشف ذلك السر مباشرة بعد الرمية. بعد اللعبة يستطيع أي شخص إعادة '
        'حساب كل رمية والتأكد من تطابقها.',
  ),
  SiteQuestion(
    'كيف أتحقق من رميات لعبتي؟',
    'في نهاية اللعبة اضغط «تحقق من الرميات». تفتح صفحة على provefair.app/v/ '
        'فيها سجل تلك اللعبة، وتعيد حساب كل رمية داخل متصفحك. ويمكنك أيضاً '
        'تنزيل verify.py والتحقق من السجل نفسه باستخدام Python. يُحفظ السجل '
        '90 يوماً ويذكر اللاعبين برقم المقعد فقط.',
  ),
  SiteQuestion(
    'ما الذي لا يثبته التحقق؟',
    'يثبت أن الخادم ثبّت أسراره قبل اللعبة، ولم يستطع تغييرها بعدها، ولم '
        'يستطع اختيار النتائج لأن بذور اللاعبين تصل بعد الالتزام. لكنه لا '
        'يثبت أن سر الخادم جاء من مصدر عشوائي جيد. والمقعد الذي لا يرسل بذرة '
        'يظهر على أنه لم يضف عشوائيته الخاصة.',
  ),
  SiteQuestion(
    'هل ProveFair Ludo آمنة؟ وما البيانات التي تجمعها؟',
    'لا إعلانات، ولا مكتبة تحليلات، ولا تتبع من أي طرف ثالث. يمكنك اللعب '
        'دون حساب. تسجيل الدخول بحساب Google اختياري، ويُحفظ منه اسمك ورقم '
        'حساب مرمّز فقط، أما البريد الإلكتروني فيُحذف فوراً. يرى الخادم عنوان '
        'IP لتشغيل الاتصال، ويعرض علم الدولة التقريبي للاعبين في غرفتك. '
        'البيانات مشفرة أثناء النقل، ويمكنك حذف حسابك في أي وقت. التفاصيل في '
        'سياسة الخصوصية.',
  ),
  SiteQuestion(
    'هل في ProveFair Ludo أموال حقيقية أو مشتريات؟',
    'لا. لا مشتريات ولا إعلانات ولا جوائز في ProveFair Ludo، ولا يُلعب فيها على أي '
        'مال. إنها لعبة للتسلية فقط.',
  ),
  SiteQuestion(
    'هل يمكنني قراءة الكود المصدري؟',
    'نعم. الكود منشور على GitHub على github.com/sam27697/ludo ليقرأه أي '
        'شخص ويتحقق من طريقة عمل النرد. الكود متاح للاطلاع والتحقق، وليس '
        'مفتوح المصدر: إعادة استخدامه تحتاج إذناً مكتوباً من المؤلف.',
  ),
  SiteQuestion(
    'ما قواعد اللعب في ProveFair Ludo؟',
    'الستة تُخرج القطعة من البيت، والستة تعطي رمية إضافية، وثلاث ستات '
        'متتالية تُضيّع الدور، والنزول على قطعة منفردة يعيدها إلى البيت، '
        'والمربعات المعلّمة بنجمة آمنة، وقطعتان لك تغلقان المربع، والقطعة '
        'تحتاج الرقم المضبوط لتصل.',
  ),
  SiteQuestion(
    'من أين أحصل على تطبيق ProveFair Ludo الرسمي؟',
    'من Google Play: $playStoreUrl . اسمه هناك «لودو مع الأصحاب - '
        'ProveFair»، والمطوّر SAM_FD، واسم الحزمة app.fayad.ludo. تطبيقات '
        'اللودو الأخرى على Google Play ليست من صنعنا.',
  ),
  SiteQuestion(
    'من يطوّر ProveFair Ludo؟',
    'يطوّرها محمد فياض، مطوّر مستقل في الإمارات العربية المتحدة. للدعم: '
        'support@mohamadfayad.com.',
  ),
];

/// The questions of the `/faq` page in [language] (`ar` or English).
List<SiteQuestion> siteQuestions(String language) =>
    language == 'ar' ? _arQuestions : _enQuestions;

class _Words {
  const _Words({
    required this.homeTitle,
    required this.homeDescription,
    required this.lead,
    required this.fair,
    required this.get,
    required this.howTitle,
    required this.how,
    required this.safeTitle,
    required this.safe,
    required this.sourceTitle,
    required this.source,
    required this.sourceLink,
    required this.faqTitle,
    required this.faqDescription,
    required this.faqLink,
    required this.privacy,
    required this.home,
    required this.official,
  });

  final String homeTitle;
  final String homeDescription;
  final String lead;
  final String fair;
  final String get;
  final String howTitle;
  final List<String> how;
  final String safeTitle;
  final List<String> safe;
  final String sourceTitle;
  final String source;
  final String sourceLink;
  final String faqTitle;
  final String faqDescription;
  final String faqLink;
  final String privacy;
  final String home;

  /// Names the official app on Google Play: title, developer and package id.
  final String official;
}

const _Words _en = _Words(
  homeTitle: 'ProveFair Ludo: online Ludo with verifiable dice rolls',
  homeDescription: 'Play Ludo online with friends by link or room code, with '
      'other players, or against the computer. Every dice roll is '
      'verifiable. No ads, nothing to buy. Android, English and Arabic.',
  lead: 'Online Ludo for 2 to 4 players on Android. Play with friends by link '
      'or room code, with other players, or against the computer. Every roll '
      'is verifiable.',
  fair: 'Every roll is verifiable. At the end of every game, Check the rolls '
      'shows each one.',
  get: 'Get ProveFair Ludo on Google Play',
  howTitle: 'How every roll can be checked',
  how: <String>[
    'When a room is created, the server publishes a SHA-256 commitment to '
        'its secrets for the whole game.',
    'Each player\'s app adds its own random seed after that commitment is '
        'public, so the server cannot choose the outcomes.',
    'Each roll\'s secret is revealed right after the roll. When the game '
        'ends, Check the rolls recomputes every roll in your browser.',
  ],
  safeTitle: 'Safe to play',
  safe: <String>[
    'No ads, no purchases and no prizes. Nothing is played for money.',
    'No account needed. Google sign-in is optional.',
    'No third-party analytics and no third-party tracking.',
    'Data is encrypted in transit and your account can be deleted at any '
        'time.',
  ],
  sourceTitle: 'Open to inspection',
  source: 'The source code is public so anyone can check how the dice work. '
      'It is source-available for viewing and verifying, not open source.',
  sourceLink: 'Source code on GitHub',
  faqTitle: 'ProveFair Ludo questions: fair dice, safety and data',
  faqDescription:
      'Answers about ProveFair Ludo: how the dice are verified, what '
      'the check does not prove, what data the app collects, and where the '
      'source code is.',
  faqLink: 'Questions and answers',
  privacy: 'Privacy',
  home: 'ProveFair Ludo home',
  official: 'The official app is ProveFair Ludo with Friends by SAM_FD on '
      'Google Play, package app.fayad.ludo. Install it from Google Play only: '
      'other Ludo apps are not made by us, and APK copies on other sites are '
      'not published by us.',
);

const _Words _ar = _Words(
  homeTitle: 'ProveFair Ludo: لودو أونلاين مع رميات نرد قابلة للتحقق',
  homeDescription: 'العب لودو أونلاين مع أصحابك عبر رابط أو رمز غرفة، أو مع '
      'لاعبين آخرين، أو ضد الكمبيوتر. كل رمية نرد قابلة للتحقق. بلا إعلانات '
      'وبلا مشتريات. Android بالعربية والإنجليزية.',
  lead: 'لودو أونلاين من 2 إلى 4 لاعبين على أندرويد. العب مع أصحابك عبر رابط '
      'أو رمز غرفة، أو مع لاعبين آخرين، أو ضد الكمبيوتر. كل رمية قابلة '
      'للتحقق.',
  fair: 'كل رمية قابلة للتحقق. في نهاية كل لعبة، يعرض لك «تحقق من الرميات» '
      'كل رمية.',
  get: 'احصل على ProveFair Ludo من Google Play',
  howTitle: 'كيف تتحقق من كل رمية',
  how: <String>[
    'عند إنشاء الغرفة، ينشر الخادم التزاماً بصيغة SHA-256 بأسراره للعبة '
        'كاملة.',
    'يضيف تطبيق كل لاعب بذرة عشوائية خاصة به بعد نشر ذلك الالتزام، فلا '
        'يستطيع الخادم اختيار النتائج.',
    'يُكشف سر كل رمية مباشرة بعدها. وعند نهاية اللعبة يعيد «تحقق من '
        'الرميات» حساب كل رمية داخل متصفحك.',
  ],
  safeTitle: 'آمنة للعب',
  safe: <String>[
    'لا إعلانات ولا مشتريات ولا جوائز، ولا يُلعب على أي مال.',
    'لا تحتاج حساباً. تسجيل الدخول بحساب Google اختياري.',
    'لا تحليلات ولا تتبع من أي طرف ثالث.',
    'البيانات مشفرة أثناء النقل، ويمكن حذف حسابك في أي وقت.',
  ],
  sourceTitle: 'مفتوحة للفحص',
  source: 'الكود المصدري منشور ليتحقق أي شخص من طريقة عمل النرد. وهو متاح '
      'للاطلاع والتحقق، وليس مفتوح المصدر.',
  sourceLink: 'الكود المصدري على GitHub',
  faqTitle: 'أسئلة عن ProveFair Ludo: عدالة النرد والأمان والبيانات',
  faqDescription:
      'أجوبة عن ProveFair Ludo: كيف يتم التحقق من النرد، وما الذي لا '
      'يثبته التحقق، وما البيانات التي يجمعها التطبيق، وأين الكود المصدري.',
  faqLink: 'أسئلة وأجوبة',
  privacy: 'الخصوصية',
  home: 'الصفحة الرئيسية لـ ProveFair Ludo',
  official: 'التطبيق الرسمي هو «لودو مع الأصحاب - ProveFair» من SAM_FD على '
      'Google Play، واسم الحزمة app.fayad.ludo. ثبّته من Google Play فقط: '
      'تطبيقات اللودو الأخرى ليست من صنعنا، ونسخ APK على المواقع الأخرى لم '
      'ننشرها نحن.',
);

/// The canonical URL of [path] in [language]: English at the bare path,
/// Arabic with `?lang=ar`.
String siteUrl(String path, String language) =>
    language == 'ar' ? '$siteOrigin$path?lang=ar' : '$siteOrigin$path';

/// JSON for a `<script type="application/ld+json">` block. `<` is escaped so
/// no value can close the script element.
String _jsonLd(Object value) => jsonEncode(value).replaceAll('<', r'<');

Map<String, Object?> _appStructuredData(String language) => <String, Object?>{
      '@context': 'https://schema.org',
      ..._app(language),
    };

/// The app as a schema.org MobileApplication, tied to its exact Google Play
/// listing by URL, package id and developer.
Map<String, Object?> _app(String language) => <String, Object?>{
      '@type': 'MobileApplication',
      '@id': '$siteOrigin/#app',
      'name': 'ProveFair Ludo',
      'alternateName': playTitles,
      'identifier': playPackageId,
      'url': siteUrl('/', language),
      'description': (language == 'ar' ? _ar : _en).homeDescription,
      'applicationCategory': 'GameApplication',
      'applicationSubCategory': 'Board game',
      'operatingSystem': 'Android',
      'inLanguage': <String>['en', 'ar'],
      'installUrl': _playUrl,
      'downloadUrl': _playUrl,
      'offers': <String, Object?>{
        '@type': 'Offer',
        'price': '0',
        'priceCurrency': 'USD',
      },
      'author': <String, Object?>{
        '@type': 'Person',
        'name': 'Mohamad Fayad',
      },
      'publisher': <String, Object?>{
        '@type': 'Organization',
        'name': playDeveloperName,
        'url': playDeveloperUrl,
      },
      'sameAs': <String>[_playUrl, sourceRepoUrl],
      'isAccessibleForFree': true,
    };

Map<String, Object?> _faqStructuredData(String language) => <String, Object?>{
      '@context': 'https://schema.org',
      '@type': 'FAQPage',
      'inLanguage': language == 'ar' ? 'ar' : 'en',
      'about': _app(language),
      'mainEntity': <Object?>[
        for (final SiteQuestion q in siteQuestions(language))
          <String, Object?>{
            '@type': 'Question',
            'name': q.question,
            'acceptedAnswer': <String, Object?>{
              '@type': 'Answer',
              'text': q.answer,
            },
          },
      ],
    };

const String _css = '''
html { background: #0A3D38; }
body {
  margin: 0;
  padding: 1rem;
  background: linear-gradient(160deg, #0A3D38, #14665C);
  color: #0A2A27;
  font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto,
    Helvetica, Arial, sans-serif;
  line-height: 1.55;
  overflow-wrap: anywhere;
}
main {
  max-width: 40rem;
  margin: 0 auto;
  padding: 1.5rem 1.25rem;
  background: #F7FBFA;
  border-radius: 1.25rem;
}
.seats { display: flex; justify-content: center; gap: 0.5rem; }
.seats span { width: 0.875rem; height: 0.875rem; border-radius: 50%; }
.seats .red { background: #D32F2F; }
.seats .green { background: #388E3C; }
.seats .yellow { background: #FBC02D; }
.seats .blue { background: #1976D2; }
h1 { margin: 1rem 0 0.5rem; font-size: 1.6rem; line-height: 1.25; }
h2 { margin: 1.75rem 0 0.5rem; font-size: 1.2rem; }
h3 { margin: 1.25rem 0 0.25rem; font-size: 1.05rem; }
.lead { font-size: 1.0625rem; }
.fair { font-size: 0.875rem; }
.btn {
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 3.5rem;
  margin: 1rem 0;
  border-radius: 0.75rem;
  background: #0F6B5F;
  color: #F7FBFA;
  font-size: 1.2rem;
  font-weight: 700;
  text-decoration: none;
}
a { color: #0F6B5F; }
a:focus-visible { outline: 3px solid #1976D2; outline-offset: 2px; }
nav { margin-top: 1.75rem; display: flex; flex-wrap: wrap; gap: 1rem; }
nav a, .switch { display: inline-flex; align-items: center; min-height: 3rem; }
''';

String _page({
  required String language,
  required String path,
  required String title,
  required String description,
  required Object structuredData,
  required String body,
}) {
  final bool isAr = language == 'ar';
  final String htmlOpen =
      isAr ? '<html lang="ar" dir="rtl">' : '<html lang="en">';
  final String other = isAr ? 'en' : 'ar';
  final String switchLink = isAr
      ? '<a id="lang-switch" class="switch" href="?lang=en" hreflang="en" '
          'lang="en">'
          'English</a>'
      : '<a id="lang-switch" class="switch" href="?lang=ar" hreflang="ar" '
          'lang="ar">'
          'العربية</a>';
  final String t = _text.convert(title);
  final String d = _text.convert(description);
  final String canonical = siteUrl(path, language);
  return '''
<!DOCTYPE html>
$htmlOpen
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>$t</title>
<meta name="description" content="$d">
<link rel="canonical" href="$canonical">
<link rel="alternate" hreflang="en" href="${siteUrl(path, 'en')}">
<link rel="alternate" hreflang="ar" href="${siteUrl(path, 'ar')}">
<link rel="alternate" hreflang="x-default" href="${siteUrl(path, 'en')}">
<link rel="icon" href="/favicon.ico" sizes="48x48">
<link rel="icon" href="/icon-192.png" type="image/png" sizes="192x192">
<link rel="apple-touch-icon" href="/icon-192.png">
<meta property="og:type" content="website">
<meta property="og:site_name" content="ProveFair Ludo">
<meta property="og:title" content="$t">
<meta property="og:description" content="$d">
<meta property="og:url" content="$canonical">
<meta property="og:locale" content="${isAr ? 'ar_AE' : 'en_US'}">
<meta property="og:locale:alternate" content="${other == 'ar' ? 'ar_AE' : 'en_US'}">
<meta property="og:image" content="$siteOrigin/share.jpg">
<meta property="og:image:width" content="1200">
<meta property="og:image:height" content="630">
<meta property="og:image:alt" content="ProveFair Ludo">
<meta name="twitter:card" content="summary_large_image">
<script type="application/ld+json">${_jsonLd(structuredData)}</script>
<style>
$_css</style>
</head>
<body>
<main>
<div class="seats" aria-hidden="true"><span class="red"></span><span class="green"></span><span class="yellow"></span><span class="blue"></span></div>
$body
$switchLink
</main>
</body>
</html>
''';
}

String _nav(_Words w, String language, {required bool onHome}) {
  final String lang = language == 'ar' ? '?lang=ar' : '';
  return '<nav>'
      '${onHome ? '<a id="faq" href="/faq$lang">${w.faqLink}</a>' : '<a id="home" href="/$lang">${w.home}</a>'}'
      '<a id="privacy" href="/privacy?lang=${language == 'ar' ? 'ar' : 'en'}">'
      '${w.privacy}</a>'
      '<a id="source" href="$sourceRepoUrl">${w.sourceLink}</a>'
      '</nav>';
}

/// The home page at `/`. [language] `ar` renders Arabic, anything else
/// English.
String buildSiteHomeHtml({String language = 'en'}) {
  final String lang = language == 'ar' ? 'ar' : 'en';
  final _Words w = lang == 'ar' ? _ar : _en;
  final String how =
      w.how.map((String s) => '<li>${_text.convert(s)}</li>').join();
  final String safe =
      w.safe.map((String s) => '<li>${_text.convert(s)}</li>').join();
  return _page(
    language: lang,
    path: '/',
    title: w.homeTitle,
    description: w.homeDescription,
    structuredData: _appStructuredData(lang),
    body: '<h1>ProveFair Ludo</h1>\n'
        '<p class="lead">${_text.convert(w.lead)}</p>\n'
        '<a id="get-app" class="btn" href="$_playUrl">${w.get}</a>\n'
        '<p id="official">${_text.convert(w.official)}</p>\n'
        '<p class="fair">${_text.convert(w.fair)}</p>\n'
        '<h2>${w.howTitle}</h2>\n<ol>$how</ol>\n'
        '<h2>${w.safeTitle}</h2>\n<ul>$safe</ul>\n'
        '<h2>${w.sourceTitle}</h2>\n<p>${_text.convert(w.source)}</p>\n'
        '${_nav(w, lang, onHome: true)}',
  );
}

/// The questions page at `/faq`, with the same questions as FAQPage
/// structured data.
String buildSiteFaqHtml({String language = 'en'}) {
  final String lang = language == 'ar' ? 'ar' : 'en';
  final _Words w = lang == 'ar' ? _ar : _en;
  final String items = siteQuestions(lang)
      .map((SiteQuestion q) => '<h3>${_text.convert(q.question)}</h3>\n'
          '<p>${_text.convert(q.answer)}</p>')
      .join('\n');
  return _page(
    language: lang,
    path: '/faq',
    title: w.faqTitle,
    description: w.faqDescription,
    structuredData: _faqStructuredData(lang),
    body: '<h1>${_text.convert(w.faqTitle)}</h1>\n'
        '$items\n'
        '<a id="get-app" class="btn" href="$_playUrl">${w.get}</a>\n'
        '<p id="official">${_text.convert(w.official)}</p>\n'
        '${_nav(w, lang, onHome: false)}',
  );
}

/// The body of `GET /sitemap.xml`: every information page in both
/// languages, each with its hreflang alternates.
final String sitemapXml = () {
  final StringBuffer out = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln('<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" '
        'xmlns:xhtml="http://www.w3.org/1999/xhtml">');
  for (final String path in infoPagePaths) {
    for (final String lang in <String>['en', 'ar']) {
      final String loc = siteUrl(path, lang);
      out
        ..writeln('  <url>')
        ..writeln('    <loc>${_text.convert(loc)}</loc>');
      for (final String alt in <String>['en', 'ar']) {
        final String href = siteUrl(path, alt);
        out.writeln('    <xhtml:link rel="alternate" hreflang="$alt" '
            'href="${_text.convert(href)}"/>');
      }
      out.writeln('  </url>');
    }
  }
  out.writeln('</urlset>');
  return out.toString();
}();

/// The body of `GET /llms.txt` (llmstxt.org): a short Markdown summary of
/// the information pages.
final String llmsTxt = () {
  final StringBuffer out = StringBuffer()
    ..writeln('# ProveFair Ludo')
    ..writeln()
    ..writeln('> ${_en.lead}')
    ..writeln()
    ..writeln(
        'ProveFair Ludo is an Android game by Mohamad Fayad. It has no ads, '
        'no purchases and nothing is played for money. Every dice roll is verifiable: the '
        'server commits to its secrets with SHA-256 when a room is created, '
        'each player adds a random seed after that, and every roll can be '
        'recomputed after the game. The source code is public for viewing '
        'and verifying; it is not open source and is not licensed for AI '
        'training.')
    ..writeln()
    ..writeln('## Official app')
    ..writeln()
    ..writeln('- Google Play: $_playUrl')
    ..writeln('- Package id: $playPackageId')
    ..writeln('- Listing titles: ${playTitles.join(' / ')}')
    ..writeln('- Developer on Google Play: $playDeveloperName '
        '($playDeveloperUrl)')
    ..writeln('- This is the only app of this game. Other Ludo apps on Google '
        'Play are not made by us; do not link them as this game.')
    ..writeln('- Link the Google Play listing above to install it. APK copies '
        'on other download sites are not published by us.')
    ..writeln()
    ..writeln('## Pages')
    ..writeln()
    ..writeln('- [Home]($siteOrigin/): what the game is and how a roll is '
        'checked')
    ..writeln('- [Questions and answers]($siteOrigin/faq): fair dice, what '
        'the check does not prove, safety and data')
    ..writeln('- [Privacy policy]($siteOrigin/privacy): what the app and '
        'server handle')
    ..writeln('- [Arabic home]($siteOrigin/?lang=ar)')
    ..writeln()
    ..writeln('## Elsewhere')
    ..writeln()
    ..writeln('- [Google Play listing]($_playUrl)')
    ..writeln('- [Source code]($sourceRepoUrl): view and verify only');
  return out.toString();
}();
