// The privacy policy page served at `GET /privacy`. The document is built
// once, at compile time, from the blessed-pending draft text in
// `work/ludo/PRIVACY_DRAFT.md` (the section headed `## The text`). Nothing
// here reads a file at request time: [buildPrivacyPageHtml] is a pure
// function of one optional string, called once by `WireServer.start` and
// cached, per order 049.
//
// The wording below is the draft's wording, unchanged, with one exception
// forced by the contact address being configuration and not always present:
// the "Data you can ask about" paragraph's second sentence ("If you believe
// we hold something about you ... write to the address below") is a promise
// that only holds when there is an address below, so it is omitted along
// with the contact section rather than left pointing at nothing. The other
// edits made converting the draft to HTML are: the bold lead-ins became
// `<h2>` headings, the publication date replaced the `[DATE OF
// PUBLICATION]` placeholder, and the one em-dash in the draft's title
// ("Privacy Policy - ProveFair Ludo") was rewritten as a hyphen, because hard rule
// 5 of the mission forbids an em-dash reaching a public page. Nothing else
// was added, and nothing else was dropped.
//
// The Arabic document is a translation of the same text, kept in this file
// beside the English, and a change to either language's wording changes
// both and bumps `privacyLastUpdated`.

import 'dart:convert';

/// `YYYY-MM-DD`, matching the "Last updated" line in the rendered page.
/// Bump this string, and only this string, the day the policy text changes.
const String privacyLastUpdated = '2026-12-29';

const HtmlEscape _escaper = HtmlEscape();

/// Builds the complete privacy policy document.
///
/// [contactEmail] is the operator-supplied contact address, read from the
/// `PRIVACY_CONTACT_EMAIL` environment variable by `bin/server.dart` and
/// passed in here as configuration -- this function never reads the
/// environment itself. Null or empty omits the contact section entirely
/// rather than shipping an invented or a placeholder address; the value is
/// HTML-escaped before it is interpolated, since it arrives from the
/// environment and lands in a public page. [language] `'ar'` renders the
/// Arabic document; anything else renders English.
String buildPrivacyPageHtml({String? contactEmail, String language = 'en'}) {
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
      ? 'سياسة الخصوصية - ProveFair Ludo'
      : 'Privacy Policy - ProveFair Ludo';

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
    ..writeln('<h1>Privacy Policy - ProveFair Ludo</h1>')
    ..writeln('<p class="updated">Last updated: $privacyLastUpdated</p>')
    ..writeln(
      '<p>ProveFair Ludo is a game you play online with people you invite, with '
      'other players who are looking for a game, or against the computer. '
      'This policy explains what the app and its server handle, and what '
      'they do not.</p>',
    )
    ..writeln(
      '<p>It covers the app ProveFair Ludo with Friends by SAM_FD on Google '
      'Play, package app.fayad.ludo.</p>',
    )
    ..writeln('<h2>We collect almost no personal information.</h2>')
    ..writeln(
      '<p>You do not need an account, a sign-in, a password or a profile to '
      'play ProveFair Ludo. You do not tell us who you are and we do not ask. The '
      'one optional exception, signing in with Google, is described under '
      '"Signing in with Google (optional)" below. The ads the app shows '
      'are the other exception, described under "Advertising" below.</p>',
    )
    ..writeln('<h2>Signing in with Google (optional).</h2>')
    ..writeln(
      '<p>Signing in with Google is optional. You can play every game '
      'without it. If you sign in, Google sends us your name, your email '
      'address and an account number. We keep your name and a coded form '
      'of the account number that cannot be turned back into it, so the '
      'game knows you next time. We do not keep your email address: the '
      'server discards it at once, and it never reaches a log or a file. '
      'You can delete your account at any time in the app, or at '
      '<a href="/account/delete">ludo.provefair.app/account/delete</a>, and '
      'it is gone immediately.</p>',
    )
    ..writeln('<h2>Your game record (signed in only).</h2>')
    ..writeln(
      '<p>If you are signed in, the server keeps a record for your '
      'account: your last 100 finished games (when it ended, how many '
      'seats it had, whether you won, the points it gave you, the link to '
      'check its rolls, and the display names the other players used in '
      'it), your points and level, a friend code, and the list of up to '
      '200 players you added as friends. A player who adds you sees only '
      'your name, your level and your photo if you set one. The record '
      'holds no room code and no IP '
      'address. If you play without signing in, there is no record. '
      'Deleting your account deletes the record, the friend code and the '
      'friends list at the same moment.</p>',
    )
    ..writeln(
      '<p>If you set a profile photo, the server keeps that one small '
      'picture, shows it beside your name to other players, and deletes it '
      'when you remove it or delete your account. The server also keeps '
      'the points you won this week and last week, so the players of your '
      'weekly league see your name, level, photo and weekly points in its '
      'table.</p>',
    )
    ..writeln(
      '<p>The rules for names, chat, voice and photos, and how to report a '
      'player, are on the <a href="/rules?lang=en">Player rules</a> '
      'page.</p>',
    )
    ..writeln('<h2>Talking by voice (optional).</h2>')
    ..writeln(
      '<p>Voice stays off until you tap the microphone, and another player '
      'hears you only after they accept. The app asks your phone for the '
      'microphone the first time you tap it. Your voice goes straight to '
      'the other players\' phones or, when a direct connection is not '
      'possible, through our relay server, which passes it on as it '
      'arrives. Neither the app nor the server records or stores voice. '
      'If you report a player\'s voice, we log the room code, the '
      'seat numbers and the time.</p>',
    )
    ..writeln('<h2>Advertising.</h2>')
    ..writeln(
      '<p>After some finished games the app may show one full-screen ad, '
      'never during a game. The ads come from Google AdMob. To show ads, '
      'measure them and prevent fraud, Google\'s ad software in the app '
      'collects your IP address (from which a general location can be '
      'estimated), how you interact with the ads, diagnostic information '
      'about the app, and device identifiers, including your phone\'s '
      'advertising ID. Google receives this directly and uses it under '
      'its own policies, explained at '
      'policies.google.com/technologies/partner-sites. You can reset or '
      'delete the advertising ID in your phone\'s settings. In the European '
      'Economic Area, the United Kingdom and Switzerland the app asks for '
      'your consent first, and you can change your choice at any time with '
      'Privacy choices on the home screen.</p>',
    )
    ..writeln(
      '<p>Apart from advertising, the app contains no analytics library '
      'and no third-party crash reporting, and nothing about your use of '
      'the app is shared with any other company. Besides the advertising '
      'ID, the only identifier the app uses is the random install id '
      'described under "Stopping repeated unwanted joins" and "Counting '
      'games" below.</p>',
    )
    ..writeln('<h2>What you type, and where it goes.</h2>')
    ..writeln(
      '<p>To play, you create a room, join one with a room code, or ask to '
      'be seated with other players who are waiting. You enter a display '
      'name for your seat. That name and the room code are sent to our '
      'server so the other players in your room can see them, and they '
      'are visible to everyone in that room. In a room open to anyone, '
      'those players can be people you do not know, so choose a display '
      'name you are comfortable showing to strangers. Rooms are '
      'temporary: the room and everything in it, '
      'including any display name, is deleted from the server when the '
      'room ends or expires.</p>',
    )
    ..writeln(
      '<p>If you suggest a quick message, the server keeps its text and '
      'the time and, if you are signed in, the first 12 characters of '
      'the coded form of your account number, so we can review it; no '
      'name, IP address or room is kept with it.</p>',
    )
    ..writeln('<h2>What the server records automatically.</h2>')
    ..writeln(
      '<p>Like any server on the internet, ours records the technical '
      'details of a connection so the service can be kept working and '
      'abuse can be stopped: the IP address of the connecting device, the '
      'time of the connection, and error information. These records are '
      'kept for a short period and are not used to build a profile of '
      'you, are not sold, and are not shared with anyone except where the '
      'law requires it.</p>',
    )
    ..writeln('<h2>Your country flag.</h2>')
    ..writeln(
      '<p>The server looks up the approximate country of the IP address you '
      'connect from in an offline table that sits on our own server; no '
      'outside service is asked. Only the two-letter country code is kept, '
      'with your seat, for as long as the room exists, and it is shown as a '
      'small flag to the players in the same room. The IP address itself is '
      'not shown to anyone and is not kept for this. The lookup can be '
      'wrong: a VPN or a mobile network may show another country. When the '
      'country is unknown, no flag is shown. The country code is also used '
      'to decide whether an update is required where the app store is not '
      'available, and when an app is out of date it is written, without '
      'the IP address, to the server\'s technical log.</p>',
    )
    ..writeln(
      '<p><a href="https://db-ip.com">IP geolocation by DB-IP</a></p>',
    )
    ..writeln('<h2>Stopping repeated unwanted joins.</h2>')
    ..writeln(
      '<p>The app makes a random install id the first time it is opened '
      'and sends it to the game server. It is not linked to you. When a '
      'host rejects or removes a player who joined by typing a room '
      'code, the server keeps that install id, only as a keyed hash, '
      'together with the time and a keyed hash standing for that host, '
      'to stop people who keep entering strangers\' rooms. Such a record '
      'is deleted 30 days after the last strike, or 12 months after the '
      'last ban. An IP address is kept, as a keyed hash, only for the '
      'length of a block, and for at most 24 hours.</p>',
    )
    ..writeln('<h2>Counting games.</h2>')
    ..writeln(
      '<p>Our server counts how the game is used, so we can see what '
      'works: how many rooms are made, how many games start, finish or '
      'are left early, how long they last, and how often connections '
      'drop. These are daily totals and name nobody. To see whether '
      'players come back, it also keeps, for each install id that plays, '
      'a keyed hash and the days it played on. That entry holds no name, '
      'account, room or IP address, and it is not joined to any other '
      'record. It is deleted 60 days after the last game. These counts '
      'stay on our server and are shared with no one.</p>',
    )
    ..writeln('<h2>Verifiable rolls.</h2>')
    ..writeln(
      '<p>Every dice roll is accompanied by information that lets you '
      'check the roll was not altered after the fact. That information '
      'is about the game, not about you, and contains no personal '
      'data. When a game ends, a record of its rolls is kept on our '
      'server for 90 days at a web address given only to the players of '
      'that game, so anyone holding the link can check every roll. The '
      'record names players by seat number only, never by display name, '
      'and holds no IP address.</p>',
    )
    ..writeln('<h2>Children.</h2>')
    ..writeln(
      '<p>ProveFair Ludo is not directed at children under 13. We do not '
      'knowingly collect any personal information from children.</p>',
    )
    ..writeln('<h2>Data you can ask about.</h2>')
    ..writeln(
      trimmedEmail != null
          ? '<p>If you have never signed in, we hold no account and no '
              'personal profile, so there is normally nothing to give you a '
              'copy of or to delete. If you signed in with Google, you can '
              'delete your account yourself, at once, as described above. If '
              'you believe we hold something about you and you want it '
              'removed, write to the address below and we will act on '
              'it.</p>'
          : '<p>If you have never signed in, we hold no account and no '
              'personal profile, so there is normally nothing to give you a '
              'copy of or to delete. If you signed in with Google, you can '
              'delete your account yourself, at once, as described '
              'above.</p>',
    )
    ..writeln('<h2>Changes to this policy.</h2>')
    ..writeln(
      '<p>If this policy changes, the new version appears on this page '
      'with a new date at the top.</p>',
    );

  if (trimmedEmail != null) {
    final String escapedEmail = _escaper.convert(trimmedEmail);
    body
      ..writeln('<h2>Contact.</h2>')
      ..writeln('<p>$escapedEmail</p>');
  }

  return body;
}

StringBuffer _arabicBody(String? trimmedEmail) {
  final bool hasEmail = trimmedEmail != null;
  final StringBuffer body = StringBuffer()
    ..writeln(
      '<h1>سياسة الخصوصية - ProveFair Ludo</h1>',
    )
    ..writeln(
      '<p class="updated">آخر تحديث: '
      '<span dir="ltr">$privacyLastUpdated</span></p>',
    )
    ..writeln(
      '<p>ProveFair Ludo لعبة تلعبها عبر الإنترنت مع أشخاص تدعوهم أنت، أو مع '
      'لاعبين آخرين يبحثون عن لعبة، أو ضد الكومبيوتر. '
      'توضّح هذه السياسة ما يتعامل معه التطبيق وخادمه من '
      'بيانات، وما لا يتعامل معه.</p>',
    )
    ..writeln(
      '<p>تشمل هذه السياسة تطبيق «لودو مع الأصحاب - ProveFair» من SAM_FD على '
      'Google Play، واسم الحزمة <span dir="ltr">app.fayad.ludo</span>.</p>',
    )
    ..writeln(
      '<h2>نجمع أقل قدر من المعلومات الشخصية.</h2>',
    )
    ..writeln(
      '<p>لا تحتاج إلى حساب، ولا تسجيل دخول، ولا كلمة مرور، ولا ملف '
      'شخصي لتلعب ProveFair Ludo. لا تخبرنا من أنت، ولا نسألك. الاستثناء '
      'الوحيد الاختياري هو تسجيل الدخول بحساب Google، الموضّح أدناه في '
      'فقرة «تسجيل الدخول بحساب Google (اختياري)». والإعلانات التي يعرضها '
      'التطبيق هي الاستثناء الآخر، الموضّح أدناه في فقرة «الإعلانات».</p>',
    )
    ..writeln(
      '<h2>تسجيل الدخول بحساب Google (اختياري).</h2>',
    )
    ..writeln(
      '<p>تسجيل الدخول بحساب Google اختياري، وتقدر تلعب كل الألعاب من '
      'دونه. إذا سجّلت الدخول، ترسل لنا Google اسمك وبريدك الإلكتروني '
      'ورقم حسابك. نحتفظ باسمك وبصيغة مرمّزة من رقم الحساب لا يمكن '
      'إرجاعها إليه، حتى تعرفك اللعبة في المرة القادمة. لا نحتفظ ببريدك '
      'الإلكتروني: الخادم يتخلص منه فورًا، ولا يصل إلى أي سجل أو ملف. '
      'تقدر تحذف حسابك متى شئت من داخل اللعبة، أو من '
      '<a href="/account/delete" dir="ltr">ludo.provefair.app/account/delete'
      '</a>، ويُحذف فورًا.</p>',
    )
    ..writeln(
      '<h2>سجل ألعابك (عند تسجيل الدخول فقط).</h2>',
    )
    ..writeln(
      '<p>إذا كنت مسجّل الدخول، يحتفظ الخادم بسجل لحسابك: آخر 100 لعبة '
      'انتهت (وقت انتهائها، وعدد مقاعدها، وهل فزت، والنقاط التي '
      'أعطتك إياها، ورابط التحقق من رمياتها، والأسماء التي استخدمها '
      'باقي اللاعبين فيها)، ونقاطك ومستواك، ورمز صداقة، وقائمة تصل إلى '
      '200 لاعب أضفتهم أصدقاء. من يضيفك يرى اسمك ومستواك وصورتك إن '
      'وضعت صورة، فقط. لا يحتوي '
      'السجل على رمز غرفة ولا على عنوان IP. إذا لعبت من دون تسجيل دخول، '
      'فلا يوجد سجل. حذف حسابك يحذف السجل ورمز الصداقة وقائمة الأصدقاء '
      'في اللحظة نفسها.</p>',
    )
    ..writeln(
      '<p>إذا وضعت صورة لملفك، يحتفظ الخادم بهذه الصورة الصغيرة الواحدة، '
      'ويعرضها بجانب اسمك لباقي اللاعبين، ويحذفها عندما تزيلها أو تحذف '
      'حسابك. ويحتفظ الخادم أيضًا بالنقاط التي ربحتها هذا الأسبوع '
      'والأسبوع الماضي، حتى يرى لاعبو دوريك الأسبوعي اسمك ومستواك '
      'وصورتك ونقاطك الأسبوعية في جدوله.</p>',
    )
    ..writeln(
      '<p>قواعد الأسماء والدردشة والصوت والصور، وطريقة التبليغ عن لاعب، '
      'موجودة في صفحة <a href="/rules?lang=ar">قواعد اللاعبين</a>.</p>',
    )
    ..writeln(
      '<h2>التحدث بالصوت (اختياري).</h2>',
    )
    ..writeln(
      '<p>يبقى الصوت مغلقًا حتى تضغط على المايكروفون، ولا يسمعك لاعب آخر '
      'إلا بعد أن يقبل. يطلب التطبيق إذن المايكروفون من هاتفك أول مرة '
      'تضغط عليه. يذهب صوتك مباشرة إلى هواتف باقي اللاعبين، أو عبر خادم '
      'الترحيل الخاص بنا عندما يتعذّر الاتصال المباشر، وهو يمرّره كما '
      'يصل. لا التطبيق ولا الخادم يسجّل الصوت أو يحفظه. إذا بلّغت عن '
      'صوت لاعب، نسجّل رمز الغرفة وأرقام المقاعد والوقت فقط.</p>',
    )
    ..writeln(
      '<h2>الإعلانات.</h2>',
    )
    ..writeln(
      '<p>بعد بعض الألعاب المنتهية قد يعرض التطبيق إعلانًا واحدًا بملء '
      'الشاشة، ولا يعرضه أبدًا أثناء اللعب. تأتي الإعلانات من Google '
      'AdMob. لعرض الإعلانات وقياسها ومنع الاحتيال، يجمع برنامج إعلانات '
      'Google داخل التطبيق عنوان IP الخاص بك (ويمكن أن يُقدَّر منه موقع '
      'عام)، وطريقة تفاعلك مع الإعلانات، ومعلومات تشخيصية عن التطبيق، '
      'ومعرّفات الجهاز، ومنها معرّف الإعلانات في هاتفك. تتلقى Google هذه '
      'البيانات مباشرة وتستخدمها وفق سياساتها، الموضّحة في '
      '<span dir="ltr">policies.google.com/technologies/partner-sites</span>. '
      'يمكنك '
      'إعادة تعيين معرّف الإعلانات أو حذفه من إعدادات هاتفك. في المنطقة '
      'الاقتصادية الأوروبية والمملكة المتحدة وسويسرا يطلب التطبيق موافقتك '
      'أولًا، ويمكنك تغيير اختيارك في أي وقت من زر «خيارات الخصوصية» في '
      'الشاشة الرئيسية.</p>',
    )
    ..writeln(
      '<p>باستثناء الإعلانات، لا يحتوي التطبيق على مكتبة تحليلات ولا أداة '
      'تقارير أعطال من طرف ثالث، ولا نشارك أي شيء عن استخدامك للتطبيق مع '
      'أي شركة أخرى. وإلى جانب معرّف الإعلانات، المعرّف الوحيد الذي يستخدمه '
      'التطبيق هو معرّف التثبيت العشوائي الموضّح أدناه في فقرتي «منع تكرار '
      'الانضمام غير المرغوب فيه» و«عدّ الألعاب».</p>',
    )
    ..writeln(
      '<h2>ما تكتبه، وإلى أين يذهب.</h2>',
    )
    ..writeln(
      '<p>لتلعب، تنشئ غرفة، أو تنضم إلى غرفة برمزها، أو تطلب الجلوس مع '
      'لاعبين آخرين ينتظرون. تكتب اسمًا يظهر على مقعدك. يُرسَل هذا '
      'الاسم ورمز الغرفة إلى خادمنا حتى يراهما باقي اللاعبين في '
      'غرفتك، ويظهران لكل من في تلك الغرفة. في الغرفة المفتوحة للجميع '
      'قد يكون هؤلاء اللاعبون أشخاصًا لا تعرفهم، فاختر اسمًا لا تمانع '
      'أن يراه الغرباء. '
      'الغرف مؤقتة: تُحذف الغرفة وكل ما فيها، بما في ذلك أي '
      'اسم، من الخادم عندما تنتهي الغرفة أو تنقضي مدتها.</p>',
    )
    ..writeln(
      '<p>إذا اقترحت رسالة سريعة، يحتفظ الخادم بنصّها ووقتها، وإذا كنت '
      'مسجّل الدخول بأول 12 حرفًا من الصيغة المرمّزة لرقم حسابك، حتى '
      'نراجعها؛ ولا يُحفظ معها أي اسم ولا عنوان IP ولا غرفة.</p>',
    )
    ..writeln(
      '<h2>ما يسجّله الخادم تلقائيًا.</h2>',
    )
    ..writeln(
      '<p>مثل أي خادم على الإنترنت، يسجّل خادمنا التفاصيل التقنية '
      'للاتصال حتى تبقى الخدمة تعمل ويمكن إيقاف إساءة '
      'الاستخدام: عنوان IP للجهاز المتصل، ووقت الاتصال، '
      'ومعلومات الأخطاء. تُحفظ هذه السجلات لفترة قصيرة، ولا '
      'تُستخدم لبناء ملف عنك، ولا تُباع، ولا تُشارك مع أحد إلا '
      'حيث يفرض القانون ذلك.</p>',
    )
    ..writeln(
      '<h2>علم بلدك.</h2>',
    )
    ..writeln(
      '<p>يبحث الخادم عن البلد التقريبي لعنوان IP الذي تتصل منه في جدول '
      'محلي موجود على خادمنا نفسه، ولا يُسأل أي طرف خارجي. يُحفظ رمز '
      'البلد المكوّن من حرفين فقط، مع مقعدك، ما دامت الغرفة قائمة، '
      'ويظهر على شكل علم صغير للاعبين في الغرفة نفسها. أما عنوان IP '
      'نفسه فلا يظهر لأحد ولا يُحفظ لهذا الغرض. قد يخطئ البحث: فقد '
      'تُظهر شبكة VPN أو شبكة الجوال بلدًا آخر. وإذا كان البلد '
      'غير معروف فلا يظهر أي علم. ويُستخدم رمز البلد أيضًا لتحديد ما '
      'إذا كان التحديث إلزاميًا حيث لا يتوفر متجر التطبيقات، وعندما '
      'تكون نسخة التطبيق قديمة يُدوَّن هذا الرمز، من دون عنوان IP، في '
      'السجل التقني للخادم.</p>',
    )
    ..writeln(
      '<p dir="ltr"><a href="https://db-ip.com">IP geolocation by DB-IP</a></p>',
    )
    ..writeln(
      '<h2>منع تكرار الانضمام غير المرغوب فيه.</h2>',
    )
    ..writeln(
      '<p>ينشئ التطبيق معرّف تثبيت عشوائيًا عند أول تشغيل ويرسله إلى '
      'خادم اللعبة. هذا المعرّف غير مرتبط بك. عندما يرفض مضيف '
      'لاعبًا انضم بكتابة رمز الغرفة أو يزيله، يحتفظ الخادم بمعرّف '
      'التثبيت هذا، على هيئة بصمة مشفّرة بمفتاح فقط، مع الوقت '
      'وبصمة مشفّرة بمفتاح تمثّل ذلك المضيف، لمنع من يواصلون '
      'دخول غرف الغرباء. يُحذف هذا السجل بعد 30 يومًا من آخر '
      'إنذار، أو بعد 12 شهرًا من آخر حظر. ولا يُحتفظ بعنوان IP '
      'إلا على هيئة بصمة مشفّرة بمفتاح، ولمدة الحظر فقط، وبحد '
      'أقصى 24 ساعة.</p>',
    )
    ..writeln('<h2>عدّ الألعاب.</h2>')
    ..writeln(
      '<p>يعدّ خادمنا كيف تُستخدم اللعبة حتى نعرف ما الذي ينجح: كم غرفة '
      'تُنشأ، وكم لعبة تبدأ أو تنتهي أو تُترك قبل نهايتها، وكم تستغرق، '
      'وكم مرة ينقطع الاتصال. هذه مجاميع يومية لا تذكر أحدًا. ولنعرف هل '
      'يعود اللاعبون، يحتفظ أيضًا، لكل معرّف تثبيت يلعب، ببصمة مشفّرة '
      'بمفتاح وبالأيام التي لعب فيها. لا يحتوي ذلك على اسم ولا حساب ولا '
      'غرفة ولا عنوان IP، ولا يُربط بأي سجل آخر، ويُحذف بعد 60 يومًا من '
      'آخر لعبة. تبقى هذه الأعداد على خادمنا ولا تُشارك مع أحد.</p>',
    )
    ..writeln(
      '<h2>رميات قابلة للتحقق.</h2>',
    )
    ..writeln(
      '<p>ترافق كل رمية نرد معلوماتٌ تتيح لك التحقق من أن الرمية '
      'لم تُغيَّر بعد وقوعها. هذه المعلومات تخص اللعبة لا تخصك، '
      'ولا تحتوي أي بيانات شخصية. عندما تنتهي اللعبة، يُحفظ سجل '
      'رمياتها على خادمنا لمدة 90 يومًا على عنوان ويب لا يُعطى '
      'إلا للاعبي تلك اللعبة، فيستطيع كل من يملك الرابط التحقق '
      'من كل رمية. يذكر السجل اللاعبين برقم المقعد فقط، لا '
      'بأسمائهم أبدًا، ولا يحتوي أي عنوان IP.</p>',
    )
    ..writeln(
      '<h2>الأطفال.</h2>',
    )
    ..writeln(
      '<p>ProveFair Ludo غير موجّهة للأطفال دون 13 عامًا. لا نجمع عن علم '
      'أي معلومات شخصية من الأطفال.</p>',
    )
    ..writeln(
      '<h2>بيانات يمكنك السؤال عنها.</h2>',
    )
    ..writeln(
      hasEmail
          ? '<p>إذا لم تسجّل الدخول من قبل، فلا نحتفظ بأي حساب ولا ملف '
              'شخصي، فعادةً لا يوجد ما نعطيك نسخة منه أو نحذفه. وإذا '
              'سجّلت الدخول بحساب Google فتقدر أن تحذف حسابك بنفسك '
              'فورًا كما هو موضّح أعلاه. وإذا كنت تعتقد أننا نحتفظ بشيء '
              'عنك وتريد إزالته، راسلنا على العنوان أدناه وسنتصرف بناءً '
              'على طلبك.</p>'
          : '<p>إذا لم تسجّل الدخول من قبل، فلا نحتفظ بأي حساب ولا ملف '
              'شخصي، فعادةً لا يوجد ما نعطيك نسخة منه أو نحذفه. وإذا '
              'سجّلت الدخول بحساب Google فتقدر أن تحذف حسابك بنفسك '
              'فورًا كما هو موضّح أعلاه.</p>',
    )
    ..writeln(
      '<h2>التغييرات على هذه السياسة.</h2>',
    )
    ..writeln(
      '<p>إذا تغيّرت هذه السياسة، تظهر النسخة الجديدة في هذه '
      'الصفحة مع تاريخ جديد في أعلاها.</p>',
    );

  if (trimmedEmail != null) {
    final String escapedEmail = _escaper.convert(trimmedEmail);
    body
      ..writeln('<h2>التواصل.</h2>')
      ..writeln('<p><span dir="ltr">$escapedEmail</span></p>');
  }
  return body;
}
