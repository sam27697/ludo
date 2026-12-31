// The player rules page served at `GET /rules` (`docs/PROTOCOL.md` section
// 53). Built the way `privacy_page.dart` builds `/privacy`: a pure function of
// one optional contact address and a language, rendered once by
// `WireServer` and cached. Every sentence describes what the product does
// today, and a change to either language changes both and bumps
// `rulesLastUpdated`.

import 'dart:convert';

/// `YYYY-MM-DD`, matching the "Last updated" line in the rendered page.
const String rulesLastUpdated = '2026-12-31';

const HtmlEscape _escaper = HtmlEscape();

/// Builds the complete player rules document.
///
/// [contactEmail] is the operator-supplied address; it is HTML-escaped, and
/// the contact section is left out without one. [language] `'ar'` renders the
/// Arabic document; anything else renders English.
String buildRulesPageHtml({String? contactEmail, String language = 'en'}) {
  final String? trimmedEmail =
      (contactEmail != null && contactEmail.trim().isNotEmpty)
          ? contactEmail
          : null;

  final bool isAr = language == 'ar';
  final StringBuffer body =
      isAr ? _arabicBody(trimmedEmail) : _englishBody(trimmedEmail);
  final String switchLink = isAr
      ? '<a id="lang-switch" class="switch" href="?lang=en" hreflang="en" '
          'lang="en">English</a>'
      : '<a id="lang-switch" class="switch" href="?lang=ar" hreflang="ar" '
          'lang="ar">العربية</a>';
  body.writeln(switchLink);
  final String htmlTag =
      isAr ? '<html lang="ar" dir="rtl">' : '<html lang="en">';
  final String title = isAr
      ? 'قواعد اللاعبين - ProveFair Ludo'
      : 'Player rules - ProveFair Ludo';

  return '''
<!DOCTYPE html>
$htmlTag
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>$title</title>
<style>
body {
  font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto,
    Helvetica, Arial, sans-serif;
  max-width: 40em;
  margin: 0 auto;
  padding: 1.5em;
  line-height: 1.5;
  color: #1a1a1a;
}
h1 {
  font-size: 1.4em;
}
h2 {
  font-size: 1.1em;
  margin-top: 1.5em;
}
p.updated {
  color: #555;
}
.switch {
  display: inline-flex;
  align-items: center;
  min-height: 3rem;
  padding: 0 0.75rem;
  color: #0F6B5F;
}
</style>
</head>
<body>
$body</body>
</html>
''';
}

StringBuffer _englishBody(String? trimmedEmail) {
  final StringBuffer body = StringBuffer()
    ..writeln('<h1>Player rules</h1>')
    ..writeln(
      '<p class="updated">Last updated: $rulesLastUpdated</p>',
    )
    ..writeln(
      '<p>These rules are for everyone who plays ProveFair Ludo. They cover '
      'your name, what you type, your voice and your photo.</p>',
    )
    ..writeln(
      '<h2 id="names">Names.</h2>',
    )
    ..writeln(
      '<p>Other players see your name in your room, and if you are signed '
      'in, in the weekly league and in their friends list. Pick a name that '
      'does not insult anyone, has no hate and no sexual words, and do not '
      'pretend to be someone else. A name that breaks these rules is shown '
      'to everyone as Player.</p>',
    )
    ..writeln(
      '<h2 id="chat">Typed chat.</h2>',
    )
    ..writeln(
      '<p>No insults, hate, threats or sexual talk. An automatic filter '
      'checks typed messages. A blocked message is not sent to anyone. If '
      'it keeps happening, typing is turned off for you for a while, and in '
      'the end it can stay off. The filter does not catch everything.</p>',
    )
    ..writeln(
      '<h2 id="voice">Voice.</h2>',
    )
    ..writeln(
      '<p>The same rules apply when you talk. You hear another player only '
      'after you accept, and you can mute them at any time. Voice is not '
      'recorded.</p>',
    )
    ..writeln(
      '<h2 id="photos">Photos.</h2>',
    )
    ..writeln(
      '<p>If you are signed in, your friends and the players in your weekly '
      'league see your photo. No nudity, hate or violence, and no photo of '
      'someone else. We remove photos that break these rules.</p>',
    )
    ..writeln(
      '<p>If you are not signed in, your photo stays on your phone and is '
      'never sent.</p>',
    )
    ..writeln(
      '<h2 id="report">Report and hide.</h2>',
    )
    ..writeln(
      '<p>In the weekly league or your friends list, tap a player to report '
      'or hide them.</p>',
    )
    ..writeln(
      '<p>In a game, open the quick messages. A player who has typed a '
      'message has a Report button and a switch to hide them.</p>',
    )
    ..writeln(
      '<p>Report opens a mail to us in your mail app. It holds the player\'s '
      'name, the time, and either the last message they typed, or their '
      'photo\'s number and where you saw them. It reaches us only when you '
      'send it.</p>',
    )
    ..writeln(
      '<p>Reporting a voice does not open a mail. Our server writes down '
      'the room code, the seat numbers and the time, and no sound. If two '
      'different players report the same voice in one game, that player\'s '
      'voice is cut off in the room.</p>',
    )
    ..writeln(
      '<p>Hiding a player from the league or the friends list works on your '
      'phone only. If they change their photo or their name, you may see '
      'them again.</p>',
    )
    ..writeln(
      '<h2 id="action">What we do.</h2>',
    )
    ..writeln(
      '<p>We read the reports you mail to us. We remove photos that break '
      'these rules.</p>',
    )
    ..writeln(
      '<p><a href="/privacy?lang=en">Privacy Policy</a></p>',
    );

  if (trimmedEmail != null) {
    final String escapedEmail = _escaper.convert(trimmedEmail);
    body
      ..writeln('<h2 id="contact">Contact.</h2>')
      ..writeln('<p>$escapedEmail</p>');
  }

  return body;
}

StringBuffer _arabicBody(String? trimmedEmail) {
  final StringBuffer body = StringBuffer()
    ..writeln('<h1>قواعد اللاعبين</h1>')
    ..writeln(
      '<p class="updated">آخر تحديث: <span '
      'dir="ltr">$rulesLastUpdated</span></p>',
    )
    ..writeln(
      '<p>هالقواعد لكل مين بيلعب <span dir="ltr">ProveFair Ludo</span>. '
      'بتخص اسمك، واللي بتكتبه، وصوتك، وصورتك.</p>',
    )
    ..writeln(
      '<h2 id="names">الأسامي.</h2>',
    )
    ..writeln(
      '<p>اللاعبين التانيين بيشوفوا اسمك بالغرفة، وإذا مسجّل دخولك، بالدوري '
      'الأسبوعي وبقائمة أصحابهم. اختار اسم ما فيه إهانة لحدا ولا كراهية ولا '
      'كلام جنسي، وما تنتحل شخصية حدا. الاسم يلي بيخالف هالقواعد بيظهر للكل '
      '<span dir="ltr">Player</span>.</p>',
    )
    ..writeln(
      '<h2 id="chat">الكتابة بالدردشة.</h2>',
    )
    ..writeln(
      '<p>ممنوع المسبّات والكراهية والتهديد والكلام الجنسي. في فلتر '
      'أوتوماتيكي بيفحص الرسايل المكتوبة. الرسالة الممنوعة ما بتنبعت لحدا. '
      'وإذا تكرر الشي، بتتوقف الكتابة عندك لفترة، وبالآخر ممكن تضل موقفة. '
      'الفلتر ما بيلقط كل شي.</p>',
    )
    ..writeln(
      '<h2 id="voice">الصوت.</h2>',
    )
    ..writeln(
      '<p>نفس القواعد وقت تحكي. ما بتسمع لاعب تاني إلا بعد ما تقبل، وفيك '
      'تكتمه بأي وقت. الصوت ما بيتسجّل.</p>',
    )
    ..writeln(
      '<h2 id="photos">الصور.</h2>',
    )
    ..writeln(
      '<p>إذا مسجّل دخولك، أصحابك ولاعبين دوريك الأسبوعي بيشوفوا صورتك. '
      'ممنوع العري والكراهية والعنف، وممنوع صورة حدا غيرك. منشيل أي صورة '
      'بتخالف هالقواعد.</p>',
    )
    ..writeln(
      '<p>إذا مو مسجّل دخولك، صورتك بتضل على موبايلك وما بتنبعت لحدا.</p>',
    )
    ..writeln(
      '<h2 id="report">التبليغ والإخفاء.</h2>',
    )
    ..writeln(
      '<p>بالدوري الأسبوعي أو بقائمة الأصحاب، اكبس على اللاعب لتبلّغ عنه أو '
      'تخبّيه.</p>',
    )
    ..writeln(
      '<p>جوّا اللعبة، افتح الرسايل السريعة. اللاعب اللي كتب رسالة بيطلع '
      'جنبه زر «بلّغ» وزر لتخبّيه.</p>',
    )
    ..writeln(
      '<p>التبليغ بيفتح إيميل إلنا بتطبيق الإيميل عندك. فيه اسم اللاعب '
      'والوقت، ومعهم يا آخر رسالة كتبها، يا رقم صورته ووين شفته. ما بيوصلنا '
      'إلا إذا بعته.</p>',
    )
    ..writeln(
      '<p>التبليغ عن الصوت ما بيفتح إيميل. السيرفر بيسجّل رمز الغرفة وأرقام '
      'المقاعد والوقت، بلا أي صوت. وإذا لاعبين اتنين بلّغوا عن نفس الصوت '
      'بنفس اللعبة، بينقطع صوت هاللاعب بالغرفة.</p>',
    )
    ..writeln(
      '<p>إخفاء لاعب من الدوري أو من قائمة الأصحاب بيشتغل على موبايلك بس. '
      'إذا غيّر صورته أو اسمه ممكن ترجع تشوفه.</p>',
    )
    ..writeln(
      '<h2 id="action">شو منعمل.</h2>',
    )
    ..writeln(
      '<p>منقرا التبليغات اللي بتبعتوها عالإيميل. ومنشيل الصور اللي بتخالف '
      'هالقواعد.</p>',
    )
    ..writeln(
      '<p><a href="/privacy?lang=ar">سياسة الخصوصية</a></p>',
    );

  if (trimmedEmail != null) {
    final String escapedEmail = _escaper.convert(trimmedEmail);
    body
      ..writeln('<h2 id="contact">التواصل.</h2>')
      ..writeln('<p><span dir="ltr">$escapedEmail</span></p>');
  }

  return body;
}
