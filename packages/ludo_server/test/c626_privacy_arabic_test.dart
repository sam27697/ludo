// Proof for order 626 / C-626 (work/ludo/orders/626-privacy-page-arabic.md),
// decisions D1 to D6, written from the contract and not from the
// implementation: the privacy page in Arabic, picked the way every other
// plain page picks its language, with the language switch every other page
// has.
//
// Every case is deterministic: no clock, no randomness, no sleeps. There is
// no seed to report; a failure message names the scenario and the command
// that re-runs it. The page builder is reached through `Function.apply`, so
// this file compiles against the base commit, where `buildPrivacyPageHtml`
// has no `language` parameter yet, and the cases fail there at the call, not
// at compile time.
//
// The English wording below is copied from `privacy_page.dart` as it stood on
// base 494c912. The Arabic wording is copied from decision D4. Neither is
// imported from the source under test, so a rewording of either document
// fails here. Order 711 replaced three paragraphs in each language (the
// intro, the advertising paragraph's last sentence, "What you type, and
// where it goes."); those constants carry the order's text verbatim. The
// English quotation marks around the section name are plain ASCII double
// quotes, written raw as the page writes its apostrophes.
//
// Interpretations the contract leaves open are listed where they are made:
//
// - "Last element of body" is checked twice: the body's markup ends with the
//   switch link, and nothing but the h1/h2/p elements and the switch link
//   is in the body at all.
// - D2 says the `.switch` rule is "equal to" the home page's; it is read as
//   the same five declarations and no others.
// - HEAD is compared to GET header by header except `content-length`, which
//   is the length of the (empty) HEAD body.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:ludo_server/ludo_server.dart';
import 'package:ludo_server/src/link_pages.dart'
    show buildHomePageHtml, buildLegacyHomePageHtml;
import 'package:test/test.dart';

const String _testFile = 'test/c626_privacy_arabic_test.dart';

String _repro(String scenario) => 'scenario: "$scenario". Deterministic, no '
    'seed. Re-run from packages/ludo_server: dart test $_testFile -N '
    '"$scenario"';

/// The room page's policy, verbatim, which D5 says `/privacy` now carries.
const String _expectedCsp = "default-src 'none'; script-src 'self'; "
    "style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; "
    "frame-ancestors 'none'";

const String _arabicLabel = 'العربية';

const String _switchToArabic =
    '<a id="lang-switch" class="switch" href="?lang=ar" hreflang="ar" '
    'lang="ar">$_arabicLabel</a>';
const String _switchToEnglish =
    '<a id="lang-switch" class="switch" href="?lang=en" hreflang="en" '
    'lang="en">English</a>';

/// Built from code points so this file itself carries neither character.
final String _emDash = String.fromCharCode(0x2014);
final String _enDash = String.fromCharCode(0x2013);

const String _hostileEmail = 'a<b>@x.test';
const String _hostileEmailEscaped = 'a&lt;b&gt;@x.test';
const String _plainEmail = 'privacy-test@example.invalid';

// ---------------------------------------------------------------------------
// The Arabic text, decision D4, in section order.
// ---------------------------------------------------------------------------

const String _arH1 = 'سياسة الخصوصية - ProveFair Ludo';
const String _arUpdatedPrefix = 'آخر تحديث: ';
const String _arUpdated =
    '$_arUpdatedPrefix<span dir="ltr">$privacyLastUpdated</span>';
const String _arIntro =
    'ProveFair Ludo لعبة تلعبها عبر الإنترنت مع أشخاص تدعوهم أنت، أو مع '
    'لاعبين آخرين يبحثون عن لعبة، أو ضد الكومبيوتر. توضّح هذه السياسة '
    'ما يتعامل معه التطبيق وخادمه من بيانات، وما لا يتعامل معه.';
const String _arCovers =
    'تشمل هذه السياسة تطبيق «لودو مع الأصحاب - ProveFair» من SAM_FD على '
    'Google Play، واسم الحزمة <span dir="ltr">app.fayad.ludo</span>.';
const String _arH2Collect = 'نجمع أقل قدر من المعلومات الشخصية.';
const String _arPCollect =
    'لا تحتاج إلى حساب، ولا تسجيل دخول، ولا كلمة مرور، ولا ملف '
    'شخصي لتلعب ProveFair Ludo. لا تخبرنا من أنت، ولا نسألك. الاستثناء '
    'الوحيد الاختياري هو تسجيل الدخول بحساب Google، الموضّح أدناه في '
    'فقرة «تسجيل الدخول بحساب Google (اختياري)». والإعلانات التي يعرضها '
    'التطبيق هي الاستثناء الآخر، الموضّح أدناه في فقرة «الإعلانات».';
const String _arH2Google = 'تسجيل الدخول بحساب Google (اختياري).';
const String _arPGoogle =
    'تسجيل الدخول بحساب Google اختياري، وتقدر تلعب كل الألعاب من '
    'دونه. إذا سجّلت الدخول، ترسل لنا Google اسمك وبريدك الإلكتروني '
    'ورقم حسابك. نحتفظ باسمك وبصيغة مرمّزة من رقم الحساب لا يمكن '
    'إرجاعها إليه، حتى تعرفك اللعبة في المرة القادمة. لا نحتفظ ببريدك '
    'الإلكتروني: الخادم يتخلص منه فورًا، ولا يصل إلى أي سجل أو ملف. '
    'تقدر تحذف حسابك متى شئت من داخل اللعبة، أو من '
    '<a href="/account/delete" dir="ltr">ludo.provefair.app/account/delete'
    '</a>، ويُحذف فورًا.';
const String _arH2Record = 'سجل ألعابك (عند تسجيل الدخول فقط).';
const String _arPRecord =
    'إذا كنت مسجّل الدخول، يحتفظ الخادم بسجل لحسابك: آخر 100 لعبة '
    'انتهت (وقت انتهائها، وعدد مقاعدها، وهل فزت، والنقاط التي '
    'أعطتك إياها، ورابط التحقق من رمياتها، والأسماء التي استخدمها '
    'باقي اللاعبين فيها)، ونقاطك ومستواك، ورمز صداقة، وقائمة تصل إلى '
    '200 لاعب أضفتهم أصدقاء. من يضيفك يرى اسمك ومستواك وصورتك إن '
    'وضعت صورة، فقط. لا يحتوي '
    'السجل على رمز غرفة ولا على عنوان IP. إذا لعبت من دون تسجيل دخول، '
    'فلا يوجد سجل. حذف حسابك يحذف السجل ورمز الصداقة وقائمة الأصدقاء '
    'في اللحظة نفسها.';
const String _arH2Voice = 'التحدث بالصوت (اختياري).';
const String _arPVoice =
    'يبقى الصوت مغلقًا حتى تضغط على المايكروفون، ولا يسمعك لاعب آخر '
    'إلا بعد أن يقبل. يطلب التطبيق إذن المايكروفون من هاتفك أول مرة '
    'تضغط عليه. يذهب صوتك مباشرة إلى هواتف باقي اللاعبين، أو عبر خادم '
    'الترحيل الخاص بنا عندما يتعذّر الاتصال المباشر، وهو يمرّره كما '
    'يصل. لا التطبيق ولا الخادم يسجّل الصوت أو يحفظه. إذا بلّغت عن '
    'صوت لاعب، نسجّل رمز الغرفة وأرقام المقاعد والوقت فقط.';
const String _arH2Ads = 'الإعلانات.';
const String _arPAds =
    'بعد بعض الألعاب المنتهية قد يعرض التطبيق إعلانًا واحدًا بملء '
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
    'الشاشة الرئيسية.';
const String _arPAds2 =
    'باستثناء الإعلانات، لا يحتوي التطبيق على مكتبة تحليلات ولا أداة '
    'تقارير أعطال من طرف ثالث، ولا نشارك أي شيء عن استخدامك للتطبيق مع '
    'أي شركة أخرى. وإلى جانب معرّف الإعلانات، المعرّف الوحيد الذي يستخدمه '
    'التطبيق هو معرّف التثبيت العشوائي الموضّح أدناه في فقرتي «منع تكرار '
    'الانضمام غير المرغوب فيه» و«عدّ الألعاب».';
const String _arH2Typed = 'ما تكتبه، وإلى أين يذهب.';
const String _arPTyped =
    'لتلعب، تنشئ غرفة، أو تنضم إلى غرفة برمزها، أو تطلب الجلوس مع '
    'لاعبين آخرين ينتظرون. تكتب اسمًا يظهر على مقعدك. يُرسَل هذا الاسم '
    'ورمز الغرفة إلى خادمنا حتى يراهما باقي اللاعبين في غرفتك، '
    'ويظهران لكل من في تلك الغرفة. في الغرفة المفتوحة للجميع قد يكون '
    'هؤلاء اللاعبون أشخاصًا لا تعرفهم، فاختر اسمًا لا تمانع أن يراه '
    'الغرباء. الغرف مؤقتة: تُحذف الغرفة وكل ما فيها، بما في ذلك أي '
    'اسم، من الخادم عندما تنتهي الغرفة أو تنقضي مدتها.';
const String _arH2Logs = 'ما يسجّله الخادم تلقائيًا.';
const String _arPLogs =
    'مثل أي خادم على الإنترنت، يسجّل خادمنا التفاصيل التقنية '
    'للاتصال حتى تبقى الخدمة تعمل ويمكن إيقاف إساءة '
    'الاستخدام: عنوان IP للجهاز المتصل، ووقت الاتصال، '
    'ومعلومات الأخطاء. تُحفظ هذه السجلات لفترة قصيرة، ولا '
    'تُستخدم لبناء ملف عنك، ولا تُباع، ولا تُشارك مع أحد إلا '
    'حيث يفرض القانون ذلك.';
const String _arH2Flag = 'علم بلدك.';
const String _arPFlag =
    'يبحث الخادم عن البلد التقريبي لعنوان IP الذي تتصل منه في جدول '
    'محلي موجود على خادمنا نفسه، ولا يُسأل أي طرف خارجي. يُحفظ رمز '
    'البلد المكوّن من حرفين فقط، مع مقعدك، ما دامت الغرفة قائمة، '
    'ويظهر على شكل علم صغير للاعبين في الغرفة نفسها. أما عنوان IP '
    'نفسه فلا يظهر لأحد ولا يُحفظ لهذا الغرض. قد يخطئ البحث: فقد '
    'تُظهر شبكة VPN أو شبكة الجوال بلدًا آخر. وإذا كان البلد '
    'غير معروف فلا يظهر أي علم. ويُستخدم رمز البلد أيضًا لتحديد ما '
    'إذا كان التحديث إلزاميًا حيث لا يتوفر متجر التطبيقات، وعندما '
    'تكون نسخة التطبيق قديمة يُدوَّن هذا الرمز، من دون عنوان IP، في '
    'السجل التقني للخادم.';
const String _arAttribution =
    '<p dir="ltr"><a href="https://db-ip.com">IP geolocation by DB-IP</a></p>';
const String _arH2Joins = 'منع تكرار الانضمام غير المرغوب فيه.';
const String _arPJoins =
    'ينشئ التطبيق معرّف تثبيت عشوائيًا عند أول تشغيل ويرسله إلى '
    'خادم اللعبة. هذا المعرّف غير مرتبط بك. عندما يرفض مضيف '
    'لاعبًا انضم بكتابة رمز الغرفة أو يزيله، يحتفظ الخادم بمعرّف '
    'التثبيت هذا، على هيئة بصمة مشفّرة بمفتاح فقط، مع الوقت '
    'وبصمة مشفّرة بمفتاح تمثّل ذلك المضيف، لمنع من يواصلون '
    'دخول غرف الغرباء. يُحذف هذا السجل بعد 30 يومًا من آخر '
    'إنذار، أو بعد 12 شهرًا من آخر حظر. ولا يُحتفظ بعنوان IP '
    'إلا على هيئة بصمة مشفّرة بمفتاح، ولمدة الحظر فقط، وبحد '
    'أقصى 24 ساعة.';
// PROTOCOL section 54, 2026-12-25.
const String _arH2Counts = 'عدّ الألعاب.';
const String _arPCounts =
    'يعدّ خادمنا كيف تُستخدم اللعبة حتى نعرف ما الذي ينجح: كم غرفة '
    'تُنشأ، وكم لعبة تبدأ أو تنتهي أو تُترك قبل نهايتها، وكم تستغرق، '
    'وكم مرة ينقطع الاتصال. هذه مجاميع يومية لا تذكر أحدًا. ولنعرف هل '
    'يعود اللاعبون، يحتفظ أيضًا، لكل معرّف تثبيت يلعب، ببصمة مشفّرة '
    'بمفتاح وبالأيام التي لعب فيها. لا يحتوي ذلك على اسم ولا حساب ولا '
    'غرفة ولا عنوان IP، ولا يُربط بأي سجل آخر، ويُحذف بعد 60 يومًا من '
    'آخر لعبة. تبقى هذه الأعداد على خادمنا ولا تُشارك مع أحد.';
const String _arH2Rolls = 'رميات قابلة للتحقق.';
const String _arPRolls =
    'ترافق كل رمية نرد معلوماتٌ تتيح لك التحقق من أن الرمية '
    'لم تُغيَّر بعد وقوعها. هذه المعلومات تخص اللعبة لا تخصك، '
    'ولا تحتوي أي بيانات شخصية. عندما تنتهي اللعبة، يُحفظ سجل '
    'رمياتها على خادمنا لمدة 90 يومًا على عنوان ويب لا يُعطى '
    'إلا للاعبي تلك اللعبة، فيستطيع كل من يملك الرابط التحقق '
    'من كل رمية. يذكر السجل اللاعبين برقم المقعد فقط، لا '
    'بأسمائهم أبدًا، ولا يحتوي أي عنوان IP.';
const String _arH2Children = 'الأطفال.';
const String _arPChildren =
    'ProveFair Ludo غير موجّهة للأطفال دون 13 عامًا. لا نجمع عن علم '
    'أي معلومات شخصية من الأطفال.';
const String _arH2Ask = 'بيانات يمكنك السؤال عنها.';
const String _arPAskWith =
    'إذا لم تسجّل الدخول من قبل، فلا نحتفظ بأي حساب ولا ملف '
    'شخصي، فعادةً لا يوجد ما نعطيك نسخة منه أو نحذفه. وإذا '
    'سجّلت الدخول بحساب Google فتقدر أن تحذف حسابك بنفسك '
    'فورًا كما هو موضّح أعلاه. وإذا كنت تعتقد أننا نحتفظ بشيء '
    'عنك وتريد إزالته، راسلنا على العنوان أدناه وسنتصرف بناءً '
    'على طلبك.';
const String _arPAskWithout =
    'إذا لم تسجّل الدخول من قبل، فلا نحتفظ بأي حساب ولا ملف '
    'شخصي، فعادةً لا يوجد ما نعطيك نسخة منه أو نحذفه. وإذا '
    'سجّلت الدخول بحساب Google فتقدر أن تحذف حسابك بنفسك '
    'فورًا كما هو موضّح أعلاه.';
const String _arH2Changes = 'التغييرات على هذه السياسة.';
const String _arPChanges = 'إذا تغيّرت هذه السياسة، تظهر النسخة الجديدة في هذه '
    'الصفحة مع تاريخ جديد في أعلاها.';
const String _arH2Contact = 'التواصل.';

// ---------------------------------------------------------------------------
// The English text, as on base 494c912, in section order.
// ---------------------------------------------------------------------------

const String _enH1 = 'Privacy Policy - ProveFair Ludo';
const String _enIntro =
    'ProveFair Ludo is a game you play online with people you invite, with '
    'other players who are looking for a game, or against the computer. '
    'This policy explains what the app and its server handle, and what '
    'they do not.';
const String _enCovers =
    'It covers the app ProveFair Ludo with Friends by SAM_FD on Google '
    'Play, package app.fayad.ludo.';
const String _enH2Collect = 'We collect almost no personal information.';
const String _enPCollect =
    'You do not need an account, a sign-in, a password or a profile to '
    'play ProveFair Ludo. You do not tell us who you are and we do not ask. The '
    'one optional exception, signing in with Google, is described under '
    '"Signing in with Google (optional)" below. The ads the app shows '
    'are the other exception, described under "Advertising" below.';
const String _enH2Google = 'Signing in with Google (optional).';
const String _enPGoogle =
    'Signing in with Google is optional. You can play every game '
    'without it. If you sign in, Google sends us your name, your email '
    'address and an account number. We keep your name and a coded form '
    'of the account number that cannot be turned back into it, so the '
    'game knows you next time. We do not keep your email address: the '
    'server discards it at once, and it never reaches a log or a file. '
    'You can delete your account at any time in the app, or at '
    '<a href="/account/delete">ludo.provefair.app/account/delete</a>, and '
    'it is gone immediately.';
const String _enH2Record = 'Your game record (signed in only).';
const String _enPRecord =
    'If you are signed in, the server keeps a record for your '
    'account: your last 100 finished games (when it ended, how many '
    'seats it had, whether you won, the points it gave you, the link to '
    'check its rolls, and the display names the other players used in '
    'it), your points and level, a friend code, and the list of up to '
    '200 players you added as friends. A player who adds you sees only '
    'your name, your level and your photo if you set one. The record '
    'holds no room code and no IP '
    'address. If you play without signing in, there is no record. '
    'Deleting your account deletes the record, the friend code and the '
    'friends list at the same moment.';
// X308, 2026-12-21: the photo and weekly league paragraph, and the quick
// message suggestion paragraph (PROTOCOL section 51.5).
const String _enPPhoto =
    'If you set a profile photo, the server keeps that one small '
    'picture, shows it beside your name to other players, and deletes it '
    'when you remove it or delete your account. The server also keeps '
    'the points you won this week and last week, so the players of your '
    'weekly league see your name, level, photo and weekly points in its '
    'table.';
// X312, 2026-12-23: the link to the player rules (PROTOCOL section 53).
const String _enPRules =
    'The rules for names, chat, voice and photos, and how to report a '
    'player, are on the <a href="/rules?lang=en">Player rules</a> page.';
const String _arPRules =
    'قواعد الأسماء والدردشة والصوت والصور، وطريقة التبليغ عن لاعب، '
    'موجودة في صفحة <a href="/rules?lang=ar">قواعد اللاعبين</a>.';
const String _enPSuggest =
    'If you suggest a quick message, the server keeps its text and '
    'the time and, if you are signed in, the first 12 characters of '
    'the coded form of your account number, so we can review it; no '
    'name, IP address or room is kept with it.';
const String _arPPhoto =
    'إذا وضعت صورة لملفك، يحتفظ الخادم بهذه الصورة الصغيرة الواحدة، '
    'ويعرضها بجانب اسمك لباقي اللاعبين، ويحذفها عندما تزيلها أو تحذف '
    'حسابك. ويحتفظ الخادم أيضًا بالنقاط التي ربحتها هذا الأسبوع '
    'والأسبوع الماضي، حتى يرى لاعبو دوريك الأسبوعي اسمك ومستواك '
    'وصورتك ونقاطك الأسبوعية في جدوله.';
const String _arPSuggest =
    'إذا اقترحت رسالة سريعة، يحتفظ الخادم بنصّها ووقتها، وإذا كنت '
    'مسجّل الدخول بأول 12 حرفًا من الصيغة المرمّزة لرقم حسابك، حتى '
    'نراجعها؛ ولا يُحفظ معها أي اسم ولا عنوان IP ولا غرفة.';
const String _enH2Voice = 'Talking by voice (optional).';
const String _enPVoice =
    'Voice stays off until you tap the microphone, and another player '
    'hears you only after they accept. The app asks your phone for the '
    'microphone the first time you tap it. Your voice goes straight to '
    'the other players\' phones or, when a direct connection is not '
    'possible, through our relay server, which passes it on as it '
    'arrives. Neither the app nor the server records or stores voice. '
    'If you report a player\'s voice, we log the room code, the '
    'seat numbers and the time.';
const String _enH2Ads = 'Advertising.';
const String _enPAds =
    'After some finished games the app may show one full-screen ad, '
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
    'Privacy choices on the home screen.';
const String _enPAds2 =
    'Apart from advertising, the app contains no analytics library '
    'and no third-party crash reporting, and nothing about your use of '
    'the app is shared with any other company. Besides the advertising '
    'ID, the only identifier the app uses is the random install id '
    'described under "Stopping repeated unwanted joins" and "Counting '
    'games" below.';
const String _enH2Typed = 'What you type, and where it goes.';
const String _enPTyped =
    'To play, you create a room, join one with a room code, or ask to '
    'be seated with other players who are waiting. You enter a display '
    'name for your seat. That name and the room code are sent to our '
    'server so the other players in your room can see them, and they are '
    'visible to everyone in that room. In a room open to anyone, those '
    'players can be people you do not know, so choose a display name you '
    'are comfortable showing to strangers. Rooms are temporary: the room '
    'and everything in it, including any display name, is deleted from '
    'the server when the room ends or expires.';
const String _enH2Logs = 'What the server records automatically.';
const String _enPLogs =
    'Like any server on the internet, ours records the technical '
    'details of a connection so the service can be kept working and '
    'abuse can be stopped: the IP address of the connecting device, the '
    'time of the connection, and error information. These records are '
    'kept for a short period and are not used to build a profile of '
    'you, are not sold, and are not shared with anyone except where the '
    'law requires it.';
const String _enH2Flag = 'Your country flag.';
const String _enPFlag =
    'The server looks up the approximate country of the IP address you '
    'connect from in an offline table that sits on our own server; no '
    'outside service is asked. Only the two-letter country code is kept, '
    'with your seat, for as long as the room exists, and it is shown as a '
    'small flag to the players in the same room. The IP address itself is '
    'not shown to anyone and is not kept for this. The lookup can be '
    'wrong: a VPN or a mobile network may show another country. When the '
    'country is unknown, no flag is shown. The country code is also used '
    'to decide whether an update is required where the app store is not '
    'available, and when an app is out of date it is written, without '
    "the IP address, to the server's technical log.";
const String _enAttribution =
    '<p><a href="https://db-ip.com">IP geolocation by DB-IP</a></p>';
const String _enH2Joins = 'Stopping repeated unwanted joins.';
const String _enPJoins =
    'The app makes a random install id the first time it is opened '
    'and sends it to the game server. It is not linked to you. When a '
    'host rejects or removes a player who joined by typing a room '
    'code, the server keeps that install id, only as a keyed hash, '
    'together with the time and a keyed hash standing for that host, '
    "to stop people who keep entering strangers' rooms. Such a record "
    'is deleted 30 days after the last strike, or 12 months after the '
    'last ban. An IP address is kept, as a keyed hash, only for the '
    'length of a block, and for at most 24 hours.';
// PROTOCOL section 54, 2026-12-25.
const String _enH2Counts = 'Counting games.';
const String _enPCounts =
    'Our server counts how the game is used, so we can see what works: '
    'how many rooms are made, how many games start, finish or are left '
    'early, how long they last, and how often connections drop. These '
    'are daily totals and name nobody. To see whether players come '
    'back, it also keeps, for each install id that plays, a keyed hash '
    'and the days it played on. That entry holds no name, account, room '
    'or IP address, and it is not joined to any other record. It is '
    'deleted 60 days after the last game. These counts stay on our '
    'server and are shared with no one.';
const String _enH2Rolls = 'Verifiable rolls.';
const String _enPRolls =
    'Every dice roll is accompanied by information that lets you '
    'check the roll was not altered after the fact. That information '
    'is about the game, not about you, and contains no personal '
    'data. When a game ends, a record of its rolls is kept on our '
    'server for 90 days at a web address given only to the players of '
    'that game, so anyone holding the link can check every roll. The '
    'record names players by seat number only, never by display name, '
    'and holds no IP address.';
const String _enH2Children = 'Children.';
const String _enPChildren =
    'ProveFair Ludo is not directed at children under 13. We do not '
    'knowingly collect any personal information from children.';
const String _enH2Ask = 'Data you can ask about.';
const String _enPAskWith =
    'If you have never signed in, we hold no account and no '
    'personal profile, so there is normally nothing to give you a '
    'copy of or to delete. If you signed in with Google, you can '
    'delete your account yourself, at once, as described above. If '
    'you believe we hold something about you and you want it '
    'removed, write to the address below and we will act on it.';
const String _enPAskWithout =
    'If you have never signed in, we hold no account and no '
    'personal profile, so there is normally nothing to give you a '
    'copy of or to delete. If you signed in with Google, you can '
    'delete your account yourself, at once, as described '
    'above.';
const String _enH2Changes = 'Changes to this policy.';
const String _enPChanges =
    'If this policy changes, the new version appears on this page '
    'with a new date at the top.';
const String _enH2Contact = 'Contact.';

/// Every h1, h2 and p of the English document, as markup, in order.
List<String> _expectedEnglish({String? escapedEmail}) => <String>[
      '<h1>$_enH1</h1>',
      '<p class="updated">Last updated: $privacyLastUpdated</p>',
      '<p>$_enIntro</p>',
      '<p>$_enCovers</p>',
      '<h2>$_enH2Collect</h2>',
      '<p>$_enPCollect</p>',
      '<h2>$_enH2Google</h2>',
      '<p>$_enPGoogle</p>',
      '<h2>$_enH2Record</h2>',
      '<p>$_enPRecord</p>',
      '<p>$_enPPhoto</p>',
      '<p>$_enPRules</p>',
      '<h2>$_enH2Voice</h2>',
      '<p>$_enPVoice</p>',
      '<h2>$_enH2Ads</h2>',
      '<p>$_enPAds</p>',
      '<p>$_enPAds2</p>',
      '<h2>$_enH2Typed</h2>',
      '<p>$_enPTyped</p>',
      '<p>$_enPSuggest</p>',
      '<h2>$_enH2Logs</h2>',
      '<p>$_enPLogs</p>',
      '<h2>$_enH2Flag</h2>',
      '<p>$_enPFlag</p>',
      _enAttribution,
      '<h2>$_enH2Joins</h2>',
      '<p>$_enPJoins</p>',
      '<h2>$_enH2Counts</h2>',
      '<p>$_enPCounts</p>',
      '<h2>$_enH2Rolls</h2>',
      '<p>$_enPRolls</p>',
      '<h2>$_enH2Children</h2>',
      '<p>$_enPChildren</p>',
      '<h2>$_enH2Ask</h2>',
      '<p>${escapedEmail != null ? _enPAskWith : _enPAskWithout}</p>',
      '<h2>$_enH2Changes</h2>',
      '<p>$_enPChanges</p>',
      if (escapedEmail != null) ...<String>[
        '<h2>$_enH2Contact</h2>',
        '<p>$escapedEmail</p>',
      ],
    ];

/// Every h1, h2 and p of the Arabic document, as markup, in order.
List<String> _expectedArabic({String? escapedEmail}) => <String>[
      '<h1>$_arH1</h1>',
      '<p class="updated">$_arUpdated</p>',
      '<p>$_arIntro</p>',
      '<p>$_arCovers</p>',
      '<h2>$_arH2Collect</h2>',
      '<p>$_arPCollect</p>',
      '<h2>$_arH2Google</h2>',
      '<p>$_arPGoogle</p>',
      '<h2>$_arH2Record</h2>',
      '<p>$_arPRecord</p>',
      '<p>$_arPPhoto</p>',
      '<p>$_arPRules</p>',
      '<h2>$_arH2Voice</h2>',
      '<p>$_arPVoice</p>',
      '<h2>$_arH2Ads</h2>',
      '<p>$_arPAds</p>',
      '<p>$_arPAds2</p>',
      '<h2>$_arH2Typed</h2>',
      '<p>$_arPTyped</p>',
      '<p>$_arPSuggest</p>',
      '<h2>$_arH2Logs</h2>',
      '<p>$_arPLogs</p>',
      '<h2>$_arH2Flag</h2>',
      '<p>$_arPFlag</p>',
      _arAttribution,
      '<h2>$_arH2Joins</h2>',
      '<p>$_arPJoins</p>',
      '<h2>$_arH2Counts</h2>',
      '<p>$_arPCounts</p>',
      '<h2>$_arH2Rolls</h2>',
      '<p>$_arPRolls</p>',
      '<h2>$_arH2Children</h2>',
      '<p>$_arPChildren</p>',
      '<h2>$_arH2Ask</h2>',
      '<p>${escapedEmail != null ? _arPAskWith : _arPAskWithout}</p>',
      '<h2>$_arH2Changes</h2>',
      '<p>$_arPChanges</p>',
      if (escapedEmail != null) ...<String>[
        '<h2>$_arH2Contact</h2>',
        '<p><span dir="ltr">$escapedEmail</span></p>',
      ],
    ];

// ---------------------------------------------------------------------------
// Reading a document.
// ---------------------------------------------------------------------------

/// Calls `buildPrivacyPageHtml` with only the arguments given, so a call
/// without [language] compiles and runs on the base commit too.
String _build({String? language, String? email, bool emailGiven = false}) {
  final Map<Symbol, Object?> named = <Symbol, Object?>{};
  if (language != null) {
    named[#language] = language;
  }
  if (email != null || emailGiven) {
    named[#contactEmail] = email;
  }
  return Function.apply(buildPrivacyPageHtml, <Object?>[], named) as String;
}

final RegExp _bodyPattern = RegExp(r'<body[^>]*>(.*)</body>', dotAll: true);
final RegExp _elementPattern =
    RegExp(r'<(h1|h2|p)\b[^>]*>.*?</\1>', dotAll: true);
final RegExp _stylePattern = RegExp(r'<style>(.*?)</style>', dotAll: true);

String _bodyOf(String doc) {
  final RegExpMatch? m = _bodyPattern.firstMatch(doc);
  if (m == null) {
    fail('no <body>...</body> in the document: $doc');
  }
  return m.group(1)!;
}

List<String> _elementsOf(String doc) => _elementPattern
    .allMatches(_bodyOf(doc))
    .map((RegExpMatch m) => m.group(0)!)
    .toList();

/// What is left of the body once every h1, h2 and p is taken out.
String _bodyRemainder(String doc) =>
    _bodyOf(doc).replaceAll(_elementPattern, '').trim();

String _styleOf(String doc) {
  final RegExpMatch? m = _stylePattern.firstMatch(doc);
  if (m == null) {
    fail('no <style> block in the document: $doc');
  }
  return m.group(1)!;
}

void _expectDocument(
  String doc,
  String language,
  List<String> expected,
  String scenario,
) {
  final bool ar = language == 'ar';
  expect(
    doc.contains(ar ? '<html lang="ar" dir="rtl">' : '<html lang="en">'),
    isTrue,
    reason: 'expected ${ar ? '<html lang="ar" dir="rtl">' : '<html lang="en">'}'
        '. ${_repro(scenario)}. Got: $doc',
  );
  if (!ar) {
    expect(
      doc.contains('dir="rtl"'),
      isFalse,
      reason: 'the English document must not carry dir="rtl". '
          '${_repro(scenario)}. Got: $doc',
    );
  }
  expect(
    doc.contains('<title>${ar ? _arH1 : _enH1}</title>'),
    isTrue,
    reason: 'expected <title>${ar ? _arH1 : _enH1}</title>. '
        '${_repro(scenario)}. Got: $doc',
  );
  expect(
    _elementsOf(doc),
    equals(expected),
    reason: 'the h1/h2/p sequence of the $language document differs from '
        'the contract, in wording, markup or order. ${_repro(scenario)}',
  );
  final String switchLink = ar ? _switchToEnglish : _switchToArabic;
  expect(
    _bodyRemainder(doc),
    switchLink,
    reason: 'outside the h1/h2/p elements the body must hold exactly the '
        'switch link $switchLink. ${_repro(scenario)}. Got: $doc',
  );
  expect(
    _bodyOf(doc).trimRight().endsWith(switchLink),
    isTrue,
    reason: 'the switch link must be the last element of <body>. '
        '${_repro(scenario)}. Got: $doc',
  );
  expect(
    'id="lang-switch"'.allMatches(doc).length,
    1,
    reason: 'exactly one #lang-switch expected. ${_repro(scenario)}',
  );
}

// ---------------------------------------------------------------------------
// HTTP plumbing.
// ---------------------------------------------------------------------------

class _Res {
  _Res(this.method, this.target, this.status, this.headers, this.body);

  final String method;
  final String target;
  final int status;
  final Map<String, String> headers;
  final String body;

  String? header(String name) => headers[name.toLowerCase()];

  String describe() => 'request $method $target answered $status with '
      'headers $headers and body of ${body.length} characters: '
      '${body.length > 400 ? '${body.substring(0, 400)}...' : body}';
}

Future<_Res> _request(
  HttpClient client,
  int port,
  String method,
  String pathAndQuery, {
  Map<String, String> headers = const <String, String>{},
}) async {
  final HttpClientRequest request = await client.openUrl(
      method, Uri.parse('http://127.0.0.1:$port$pathAndQuery'));
  headers.forEach(request.headers.set);
  final HttpClientResponse response = await request.close();
  final Map<String, String> seen = <String, String>{};
  response.headers.forEach((String name, List<String> values) {
    seen[name.toLowerCase()] = values.join(', ');
  });
  final String body = await response.transform(utf8.decoder).join();
  return _Res(method, pathAndQuery, response.statusCode, seen, body);
}

WireServer _server({String? privacyContactEmail}) {
  final FakeClock clock = FakeClock(DateTime.utc(2026, 11, 11));
  return WireServer(
    registry: RoomRegistry(clock: clock, secure: Random.secure()),
    rateLimiter: RateLimiter(clock: clock),
    clock: clock,
    privacyContactEmail: privacyContactEmail,
  );
}

String _langOf(_Res res) {
  if (res.body.contains('<html lang="ar" dir="rtl">')) {
    return 'ar';
  }
  if (res.body.contains('<html lang="en">')) {
    return 'en';
  }
  return 'neither';
}

void main() {
  // -------------------------------------------------------------------------
  // (a) the Arabic document
  // -------------------------------------------------------------------------
  group('(a) the Arabic document', () {
    test('(a1) without an address: head, sequence, short paragraph, switch',
        () {
      const String scenario = '(a1) Arabic document, no address';
      final String doc = _build(language: 'ar');
      _expectDocument(doc, 'ar', _expectedArabic(), scenario);
      expect(
        doc.contains(_arH2Contact),
        isFalse,
        reason: 'no contact heading without an address. ${_repro(scenario)}',
      );
      expect(
        doc.contains('@'),
        isFalse,
        reason: 'no address, so no "@" anywhere. ${_repro(scenario)}',
      );
      expect(
        doc.contains(_arPAskWith),
        isFalse,
        reason: 'the "write to the address below" sentence must not point at '
            'nothing. ${_repro(scenario)}',
      );
    });

    test('(a2) with an address: contact section, ltr span, sequence', () {
      const String scenario = '(a2) Arabic document, plain address';
      final String doc = _build(language: 'ar', email: _plainEmail);
      _expectDocument(
        doc,
        'ar',
        _expectedArabic(escapedEmail: _plainEmail),
        scenario,
      );
      expect(
        doc.contains('<h2>$_arH2Contact</h2>'),
        isTrue,
        reason: 'contact heading expected with an address. ${_repro(scenario)}',
      );
    });

    test('(a3) a hostile address is escaped inside the ltr span', () {
      const String scenario = '(a3) Arabic document, address a<b>@x.test';
      final String doc = _build(language: 'ar', email: _hostileEmail);
      expect(
        doc.contains('<span dir="ltr">$_hostileEmailEscaped</span>'),
        isTrue,
        reason: 'expected <span dir="ltr">$_hostileEmailEscaped</span>. '
            '${_repro(scenario)}. Got: $doc',
      );
      expect(
        doc.contains(_hostileEmail),
        isFalse,
        reason: 'the raw address must not reach the page. ${_repro(scenario)}',
      );
      _expectDocument(
        doc,
        'ar',
        _expectedArabic(escapedEmail: _hostileEmailEscaped),
        scenario,
      );
    });

    test('(a4) the date sits in an ltr span and is the exported date', () {
      const String scenario = '(a4) Arabic date span';
      final String doc = _build(language: 'ar');
      expect(
        RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(privacyLastUpdated),
        isTrue,
        reason: 'privacyLastUpdated must stay YYYY-MM-DD, got '
            '"$privacyLastUpdated". ${_repro(scenario)}',
      );
      expect(
        doc.contains(
          '<p class="updated">$_arUpdatedPrefix<span dir="ltr">'
          '$privacyLastUpdated</span></p>',
        ),
        isTrue,
        reason: 'expected the date inside <span dir="ltr">. '
            '${_repro(scenario)}. Got: $doc',
      );
    });

    test('(a5) empty and blank addresses are the no-address document', () {
      const String scenario = '(a5) Arabic document, empty and blank address';
      final String none = _build(language: 'ar');
      for (final String blank in <String>['', '   ', '\t\n']) {
        expect(
          _build(language: 'ar', email: blank),
          none,
          reason: 'address ${jsonEncode(blank)} must render exactly as no '
              'address. ${_repro(scenario)}',
        );
      }
    });

    test('(a6) the Arabic document is self-contained', () {
      const String scenario = '(a6) Arabic document, no script or external '
          'resource';
      final String lower =
          _build(language: 'ar', email: _plainEmail).toLowerCase();
      for (final String tag in <String>['<script', '<link', '<img', '<form']) {
        expect(
          lower.contains(tag),
          isFalse,
          reason: 'found $tag in the Arabic document. ${_repro(scenario)}',
        );
      }
      // Section 39 item 6: the one hyperlink the page may carry is the
      // DB-IP attribution, as an <a href>, exactly once. Any other URL fails.
      expect(
        RegExp(r'<a href="https://db-ip\.com">').allMatches(lower).length,
        1,
        reason: 'the Arabic document must carry exactly one <a href> to '
            'https://db-ip.com. ${_repro(scenario)}',
      );
      expect(
        lower.replaceAll('<a href="https://db-ip.com">', '').contains('http'),
        isFalse,
        reason: 'the Arabic document names an external URL other than the '
            'DB-IP attribution. ${_repro(scenario)}',
      );
    });

    test('(a7) the Arabic document shares the English <style> block', () {
      const String scenario = '(a7) Arabic and English CSS identical';
      expect(
        _styleOf(_build(language: 'ar')),
        _styleOf(_build(language: 'en')),
        reason: 'D3: the same CSS as English. ${_repro(scenario)}',
      );
    });
  });

  // -------------------------------------------------------------------------
  // (b) the English document
  // -------------------------------------------------------------------------
  group('(b) the English document', () {
    test('(b1) without an address: today\'s text, order, plus the switch', () {
      const String scenario = '(b1) English document, no address';
      final String doc = _build();
      _expectDocument(doc, 'en', _expectedEnglish(), scenario);
      expect(
        doc.contains('Contact.') || doc.contains('address below'),
        isFalse,
        reason: 'no contact section and no "address below" without an '
            'address. ${_repro(scenario)}',
      );
    });

    test('(b2) with an address: contact section, escaped', () {
      const String scenario = '(b2) English document, plain address';
      _expectDocument(
        _build(email: _plainEmail),
        'en',
        _expectedEnglish(escapedEmail: _plainEmail),
        scenario,
      );
    });

    test('(b3) a hostile address is escaped as before, no ltr span', () {
      const String scenario = '(b3) English document, address a<b>@x.test';
      final String doc = _build(email: _hostileEmail);
      _expectDocument(
        doc,
        'en',
        _expectedEnglish(escapedEmail: _hostileEmailEscaped),
        scenario,
      );
      expect(
        doc.contains(_hostileEmail),
        isFalse,
        reason: 'the raw address must not reach the page. ${_repro(scenario)}',
      );
    });

    test('(b4) empty and blank addresses are the no-address document', () {
      const String scenario = '(b4) English document, empty and blank address';
      final String none = _build();
      for (final String blank in <String>['', '   ', '\t\n']) {
        expect(
          _build(email: blank),
          none,
          reason: 'address ${jsonEncode(blank)} must render exactly as no '
              'address. ${_repro(scenario)}',
        );
      }
    });

    test('(b5) the default language equals language: en', () {
      const String scenario = '(b5) default language is English';
      expect(
        _build(),
        _build(language: 'en'),
        reason: 'D1: language defaults to en. ${_repro(scenario)}',
      );
      expect(
        _build(email: _plainEmail),
        _build(language: 'en', email: _plainEmail),
        reason: 'D1: language defaults to en, with an address. '
            '${_repro(scenario)}',
      );
    });

    test('(b6) any language other than exactly ar renders English', () {
      const String scenario = '(b6) unknown language renders English';
      final String english = _build(language: 'en');
      for (final String other in <String>['fr', 'AR', 'ar ', 'ar-AE', '']) {
        expect(
          _build(language: other),
          english,
          reason: 'language ${jsonEncode(other)} must render the English '
              'document. ${_repro(scenario)}',
        );
      }
    });

    test('(b7) the document is the same on every call', () {
      const String scenario = '(b7) builder is a pure function';
      expect(_build(language: 'ar'), _build(language: 'ar'),
          reason: 'two calls differ. ${_repro(scenario)}');
      expect(_build(), _build(),
          reason: 'two calls differ. ${_repro(scenario)}');
    });
  });

  // -------------------------------------------------------------------------
  // (c) both documents
  // -------------------------------------------------------------------------
  group('(c) both documents', () {
    for (final String language in <String>['en', 'ar']) {
      test(
          '(c1) $language: a .switch rule of the home page\'s five '
          'declarations, min-height 3rem', () {
        final String scenario = '(c1) $language .switch rule';
        final String doc = _build(language: language, email: _plainEmail);
        final RegExpMatch? rule =
            RegExp(r'\.switch\s*\{([^}]*)\}').firstMatch(_styleOf(doc));
        expect(
          rule,
          isNotNull,
          reason: 'no .switch rule in the $language document. '
              '${_repro(scenario)}. Got: ${_styleOf(doc)}',
        );
        final Map<String, String> declarations = <String, String>{};
        for (final String part in rule!.group(1)!.split(';')) {
          if (part.trim().isEmpty) {
            continue;
          }
          final int colon = part.indexOf(':');
          declarations[part.substring(0, colon).trim()] =
              part.substring(colon + 1).trim();
        }
        expect(
          declarations,
          <String, String>{
            'display': 'inline-flex',
            'align-items': 'center',
            'min-height': '3rem',
            'padding': '0 0.75rem',
            'color': '#0F6B5F',
          },
          reason: 'the .switch rule of the $language document must equal '
              'the home page rule (a tap target of at least 3 rem). '
              '${_repro(scenario)}',
        );
      });

      test('(c2) $language: no em-dash, en-dash, "provably" or "absolute"', () {
        final String scenario = '(c2) $language banned characters and words';
        final String doc = _build(language: language, email: _plainEmail);
        expect(
          doc.contains(_emDash),
          isFalse,
          reason: 'em-dash (U+2014) in the $language document. '
              '${_repro(scenario)}',
        );
        expect(
          doc.contains(_enDash),
          isFalse,
          reason: 'en-dash (U+2013) in the $language document. '
              '${_repro(scenario)}',
        );
        final RegExpMatch? word =
            RegExp(r'provably|absolute', caseSensitive: false).firstMatch(doc);
        expect(
          word?.group(0),
          isNull,
          reason: 'banned word in the $language document. '
              '${_repro(scenario)}',
        );
      });
    }
  });

  // -------------------------------------------------------------------------
  // (d), (e) the route
  // -------------------------------------------------------------------------
  group('(d) (e) GET /privacy', () {
    late WireServer server;
    late int port;
    late HttpClient client;

    setUpAll(() async {
      server = _server();
      await server.start(address: InternetAddress.loopbackIPv4, port: 0);
      port = server.port;
      client = HttpClient();
    });

    tearDownAll(() async {
      client.close(force: true);
      await server.close();
    });

    Future<_Res> req(
      String method,
      String target, {
      String? acceptLanguage,
    }) =>
        _request(
          client,
          port,
          method,
          target,
          headers: <String, String>{
            if (acceptLanguage != null) 'accept-language': acceptLanguage,
          },
        );

    final List<List<String?>> choices = <List<String?>>[
      // path, accept-language, expected language
      <String?>['/privacy?lang=ar', null, 'ar'],
      <String?>['/privacy/?lang=ar', null, 'ar'],
      <String?>['/privacy?lang=ar', 'en', 'ar'],
      <String?>['/privacy?lang=en', 'ar', 'en'],
      <String?>['/privacy/?lang=en', 'ar', 'en'],
      <String?>['/privacy', 'ar-AE,ar;q=0.9,en;q=0.8', 'ar'],
      <String?>['/privacy/', 'ar-AE,ar;q=0.9,en;q=0.8', 'ar'],
      <String?>['/privacy', 'ar;q=0, en', 'en'],
      <String?>['/privacy', 'ar;q=0.5, en;q=0.9', 'en'],
      <String?>['/privacy', 'ar', 'ar'],
      <String?>['/privacy', 'fr, de', 'en'],
      <String?>['/privacy', null, 'en'],
      <String?>['/privacy/', null, 'en'],
      <String?>['/privacy?lang=fr', 'ar', 'ar'],
      <String?>['/privacy?lang=fr', null, 'en'],
      <String?>['/privacy?lang=AR', 'ar', 'ar'],
      <String?>['/privacy?lang=AR', null, 'en'],
      <String?>['/privacy?lang=', 'ar', 'ar'],
    ];

    for (final List<String?> c in choices) {
      final String target = c[0]!;
      final String? accept = c[1];
      final String expected = c[2]!;
      final String name = '(d) GET $target, Accept-Language '
          '${accept ?? "(none)"} -> $expected';
      test(name, () async {
        final _Res res = await req('GET', target, acceptLanguage: accept);
        expect(res.status, 200, reason: '${_repro(name)}. ${res.describe()}');
        expect(
          _langOf(res),
          expected,
          reason: 'expected the $expected document. ${_repro(name)}. '
              '${res.describe()}',
        );
        expect(
          res.body.contains(
            expected == 'ar' ? _switchToEnglish : _switchToArabic,
          ),
          isTrue,
          reason: 'the $expected document must carry its switch link. '
              '${_repro(name)}. ${res.describe()}',
        );
      });
    }

    test('(d) both languages, no address: the whole document is served',
        () async {
      const String name = '(d) served bodies are the built documents';
      final _Res ar = await req('GET', '/privacy?lang=ar');
      _expectDocument(ar.body, 'ar', _expectedArabic(), name);
      final _Res en = await req('GET', '/privacy?lang=en');
      _expectDocument(en.body, 'en', _expectedEnglish(), name);
    });

    test('(d) the served Arabic page is read as UTF-8 and stays intact',
        () async {
      const String name = '(d) Arabic bytes round trip';
      final HttpClientRequest request = await client.getUrl(
        Uri.parse('http://127.0.0.1:$port/privacy?lang=ar'),
      );
      final HttpClientResponse response = await request.close();
      final List<int> bytes = await response.fold<List<int>>(
        <int>[],
        (List<int> all, List<int> chunk) => all..addAll(chunk),
      );
      expect(
        utf8.decode(bytes),
        _build(language: 'ar'),
        reason: 'served bytes decoded as UTF-8 must equal the Arabic '
            'document. ${_repro(name)}',
      );
    });

    test('(d) forty parallel requests, alternating language, never cross',
        () async {
      const String name = '(d) parallel requests keep their language';
      final List<Future<_Res>> pending = <Future<_Res>>[];
      final List<String> wanted = <String>[];
      for (int i = 0; i < 40; i++) {
        final bool ar = i.isEven;
        wanted.add(ar ? 'ar' : 'en');
        pending.add(
          req('GET', i % 4 < 2 ? '/privacy' : '/privacy/',
              acceptLanguage: ar ? 'ar' : 'en'),
        );
      }
      final List<_Res> done = await Future.wait(pending);
      for (int i = 0; i < done.length; i++) {
        expect(
          _langOf(done[i]),
          wanted[i],
          reason: 'request $i wanted ${wanted[i]}. ${_repro(name)}. '
              '${done[i].describe()}',
        );
      }
    });

    test('(d) one document is served again and again, byte for byte', () async {
      const String name = '(d) repeated GET is identical';
      for (final String target in <String>[
        '/privacy?lang=ar',
        '/privacy?lang=en',
      ]) {
        final _Res first = await req('GET', target);
        final _Res second = await req('GET', target);
        expect(
          second.body,
          first.body,
          reason: 'two GETs of $target differ. ${_repro(name)}',
        );
      }
    });

    final List<List<String?>> headerRequests = <List<String?>>[
      <String?>['/privacy', null],
      <String?>['/privacy/', null],
      <String?>['/privacy?lang=ar', null],
      <String?>['/privacy/?lang=ar', null],
      <String?>['/privacy', 'ar'],
      <String?>['/privacy?lang=en', 'ar'],
    ];

    for (final List<String?> h in headerRequests) {
      final String target = h[0]!;
      final String? accept = h[1];
      final String name = '(e) GET $target, Accept-Language '
          '${accept ?? "(none)"}: the D5 header set';
      test(name, () async {
        final _Res res = await req('GET', target, acceptLanguage: accept);
        expect(res.status, 200, reason: '${_repro(name)}. ${res.describe()}');
        final Map<String, String> expected = <String, String>{
          'content-type': 'text/html; charset=utf-8',
          'cache-control': 'public, max-age=3600',
          'vary': 'accept-language',
          'x-content-type-options': 'nosniff',
          'referrer-policy': 'no-referrer',
          'content-security-policy': _expectedCsp,
        };
        expected.forEach((String header, String value) {
          expect(
            res.header(header),
            value,
            reason: 'header $header expected "$value", got '
                '"${res.header(header)}". ${_repro(name)}. ${res.describe()}',
          );
        });
      });
    }

    for (final List<String?> h in headerRequests) {
      final String target = h[0]!;
      final String? accept = h[1];
      final String name = '(e) HEAD $target, Accept-Language '
          '${accept ?? "(none)"}: same headers as GET, empty body';
      test(name, () async {
        final _Res get = await req('GET', target, acceptLanguage: accept);
        final _Res head = await req('HEAD', target, acceptLanguage: accept);
        expect(head.status, 200, reason: '${_repro(name)}. ${head.describe()}');
        expect(head.body, isEmpty,
            reason: 'HEAD body must be empty. ${_repro(name)}. '
                '${head.describe()}');
        for (final String header in <String>[
          'content-type',
          'cache-control',
          'vary',
          'x-content-type-options',
          'referrer-policy',
          'content-security-policy',
        ]) {
          expect(
            head.header(header),
            isNotNull,
            reason: 'HEAD is missing $header. ${_repro(name)}. '
                '${head.describe()}',
          );
          expect(
            head.header(header),
            get.header(header),
            reason: 'HEAD $header "${head.header(header)}" differs from GET '
                '"${get.header(header)}". ${_repro(name)}',
          );
        }
      });
    }

    test('(e) the CSP lets the page\'s inline <style> through', () async {
      const String name = '(e) CSP allows inline style';
      final _Res res = await req('GET', '/privacy?lang=ar');
      final String csp = res.header('content-security-policy') ?? '';
      expect(
        csp.contains("style-src 'unsafe-inline'"),
        isTrue,
        reason: 'the page has an inline <style>; its policy must allow it. '
            'Got "$csp". ${_repro(name)}',
      );
      expect(
        res.body.contains('<style>'),
        isTrue,
        reason: 'the Arabic page has no <style> block. ${_repro(name)}',
      );
    });

    for (final String method in <String>['POST', 'PUT', 'DELETE', 'PATCH']) {
      for (final String target in <String>[
        '/privacy',
        '/privacy/',
        '/privacy?lang=ar',
      ]) {
        final String name = '(e) $method $target -> 405, allow: GET, HEAD';
        test(name, () async {
          final _Res res = await req(method, target, acceptLanguage: 'ar');
          expect(res.status, 405, reason: '${_repro(name)}. ${res.describe()}');
          expect(
            res.header('allow'),
            'GET, HEAD',
            reason: 'allow must be exactly "GET, HEAD". ${_repro(name)}. '
                '${res.describe()}',
          );
          expect(
            res.body.contains('<html'),
            isFalse,
            reason: 'a 405 must not carry the policy document. '
                '${_repro(name)}. ${res.describe()}',
          );
        });
      }
    }

    test('(e) /Privacy is still not the page, with or without ?lang', () async {
      const String name = '(e) /Privacy stays unrouted';
      final _Res res = await req('GET', '/Privacy?lang=ar');
      expect(
        res.body.contains(_arH1),
        isFalse,
        reason: 'the privacy page answered for /Privacy. ${_repro(name)}. '
            '${res.describe()}',
      );
    });
  });

  group('(d) (e) GET /privacy with a contact address configured', () {
    late WireServer server;
    late int port;
    late HttpClient client;

    setUpAll(() async {
      server = _server(privacyContactEmail: _hostileEmail);
      await server.start(address: InternetAddress.loopbackIPv4, port: 0);
      port = server.port;
      client = HttpClient();
    });

    tearDownAll(() async {
      client.close(force: true);
      await server.close();
    });

    test('(d) the Arabic route carries the escaped address in an ltr span',
        () async {
      const String name = '(d) Arabic route, address a<b>@x.test';
      final _Res res = await _request(client, port, 'GET', '/privacy?lang=ar');
      _expectDocument(
        res.body,
        'ar',
        _expectedArabic(escapedEmail: _hostileEmailEscaped),
        name,
      );
    });

    test('(d) the English route carries the escaped address', () async {
      const String name = '(d) English route, address a<b>@x.test';
      final _Res res = await _request(client, port, 'GET', '/privacy?lang=en');
      _expectDocument(
        res.body,
        'en',
        _expectedEnglish(escapedEmail: _hostileEmailEscaped),
        name,
      );
    });
  });

  // -------------------------------------------------------------------------
  // (g) order 711: the Arabic page no longer says what v1.55.0 stopped
  // being true, and its pointer to the install id section resolves.
  // -------------------------------------------------------------------------
  group('(g) order 711, the served Arabic page', () {
    late WireServer server;
    late int port;
    late HttpClient client;
    late _Res res;

    setUpAll(() async {
      server = _server();
      await server.start(address: InternetAddress.loopbackIPv4, port: 0);
      port = server.port;
      client = HttpClient();
    });

    tearDownAll(() async {
      client.close(force: true);
      await server.close();
    });

    setUp(() async {
      res = await _request(client, port, 'GET', '/privacy?lang=ar');
      expect(res.status, 200, reason: res.describe());
      expect(_langOf(res), 'ar', reason: res.describe());
    });

    test('(g1) ar: the old "no device identifier" sentence is gone', () {
      const String name = '(g1) ar: no device identifier sentence';
      const String old = 'ولا أي معرّف للجهاز';
      expect(
        res.body.contains(old),
        isFalse,
        reason: 'the page uses an install id, so it must not say "$old". '
            '${_repro(name)}. ${res.describe()}',
      );
    });

    test('(g2) ar: the page no longer limits the room to people invited', () {
      const String name = '(g2) ar: no people-you-invited wording';
      const String old = 'من دعوتهم';
      expect(
        res.body.contains(old),
        isFalse,
        reason: 'open rooms seat strangers, so the page must not say '
            '"$old". ${_repro(name)}. ${res.describe()}',
      );
    });

    test(
        '(g3) ar: the advertising paragraph names the install id section '
        'by the exact heading that section has', () {
      const String name = '(g3) ar: install id section reference';
      final String heading = _arH2Joins;
      final String quoted = heading.substring(0, heading.length - 1);
      expect(
        heading.endsWith('.'),
        isTrue,
        reason: 'test fixture: the heading constant ends with a full stop. '
            '${_repro(name)}',
      );
      expect(
        res.body.contains('<h2>$heading</h2>'),
        isTrue,
        reason: 'expected the install id section heading <h2>$heading</h2>. '
            '${_repro(name)}. ${res.describe()}',
      );
      final int headingAt = res.body.indexOf('<h2>$heading</h2>');
      final int installIdAt = res.body.indexOf('معرّف تثبيت');
      final int nextHeadingAt = res.body.indexOf('<h2>', headingAt + 1);
      expect(
        installIdAt > headingAt &&
            (nextHeadingAt < 0 || installIdAt < nextHeadingAt),
        isTrue,
        reason: 'the install id paragraph ("معرّف تثبيت", at $installIdAt) '
            'must sit under <h2>$heading</h2> (at $headingAt, next <h2> at '
            '$nextHeadingAt). ${_repro(name)}. ${res.describe()}',
      );
      final RegExpMatch? ads = RegExp(
        '<h2>${RegExp.escape(_arH2Ads)}</h2>\\s*<p>.*?</p>\\s*<p>(.*?)</p>',
        dotAll: true,
      ).firstMatch(res.body);
      expect(
        ads,
        isNotNull,
        reason: 'no paragraph under <h2>$_arH2Ads</h2>. ${_repro(name)}. '
            '${res.describe()}',
      );
      final List<String> named = RegExp('«([^»]*)»')
          .allMatches(ads!.group(1)!)
          .map((RegExpMatch m) => m.group(1)!)
          .toList();
      expect(
        named,
        <String>[quoted, 'عدّ الألعاب'],
        reason: 'the advertising paragraph must name the section exactly '
            'once, as «$quoted» (its heading without the full stop), then '
            '«عدّ الألعاب»; it names $named. ${_repro(name)}. Paragraph: ${ads.group(1)}',
      );
    });
  });

  // -------------------------------------------------------------------------
  // (f) the home page
  // -------------------------------------------------------------------------
  group('(f) the home page links to the page it came from', () {
    final RegExp privacyTag = RegExp(r'<a id="privacy"[^>]*>');

    String hrefOf(String html, String scenario) {
      final Iterable<RegExpMatch> tags = privacyTag.allMatches(html);
      expect(
        tags.length,
        1,
        reason: 'expected exactly one #privacy link. ${_repro(scenario)}',
      );
      final RegExpMatch? href =
          RegExp(r'href="([^"]*)"').firstMatch(tags.first.group(0)!);
      return href?.group(1) ?? '(no href)';
    }

    test('(f1) the English home page links /privacy?lang=en', () {
      const String name = '(f1) English home privacy link';
      final String html = buildHomePageHtml(language: 'en');
      expect(
        html.contains('href="/privacy?lang=en"'),
        isTrue,
        reason: 'expected href="/privacy?lang=en"; the link is '
            '"${hrefOf(html, name)}". ${_repro(name)}',
      );
    });

    test('(f2) the Arabic home page links /privacy?lang=ar', () {
      const String name = '(f2) Arabic home privacy link';
      final String html = buildHomePageHtml(language: 'ar');
      expect(
        html.contains('href="/privacy?lang=ar"'),
        isTrue,
        reason: 'expected href="/privacy?lang=ar"; the link is '
            '"${hrefOf(html, name)}". ${_repro(name)}',
      );
    });

    test('(f3) nothing else on the home page changed', () {
      const String name = '(f3) home page digest, link put back';
      // sha256 of the home page on base 494c912, whose privacy link is the
      // bare /privacy.
      const Map<String, String> baseDigest = <String, String>{
        'en':
            '4ab1013d8aa417057aac34aed860424ae6d8b9614525f5f1cdf027eac45c6013',
        'ar':
            'a8f7d5fe81dede644f3db8987430f651ab852d8312149a44d2a98e9efafb445f',
      };
      for (final String lang in <String>['en', 'ar']) {
        // C-633: the base digest is of the public-listing page; the
        // closed-test install block is pinned in c633_tester_path_test.dart.
        // 2026-12-09: the public home page became the information page of
        // site_pages.dart; the closed-test page keeps the base layout below
        // the install block, which c633 pins. This digest is of base 494c912
        // and is checked against the legacy builder kept for closed mode.
        final String html = buildLegacyHomePageHtml(language: lang)
            .replaceFirst('href="/privacy?lang=$lang"', 'href="/privacy"')
            // The app's name, as the base page had it.
            .replaceAll('ProveFair Ludo', 'Ludo RNG');
        expect(
          sha256.convert(utf8.encode(html)).toString(),
          baseDigest[lang],
          reason: 'the $lang home page differs from base in more than the '
              'privacy link. ${_repro(name)}',
        );
      }
    });

    group('served', () {
      late WireServer server;
      late int port;
      late HttpClient client;

      setUpAll(() async {
        server = _server();
        await server.start(address: InternetAddress.loopbackIPv4, port: 0);
        port = server.port;
        client = HttpClient();
      });

      tearDownAll(() async {
        client.close(force: true);
        await server.close();
      });

      final List<List<String?>> cases = <List<String?>>[
        // home path, accept-language of the home request, home language
        <String?>['/?lang=en', 'ar', 'en'],
        <String?>['/?lang=ar', 'en', 'ar'],
        <String?>['/', 'ar-AE,ar;q=0.9', 'ar'],
        <String?>['/', null, 'en'],
      ];

      for (final List<String?> c in cases) {
        final String home = c[0]!;
        final String? accept = c[1];
        final String lang = c[2]!;
        final String name = '(f4) GET $home, Accept-Language '
            '${accept ?? "(none)"}: the link opens the $lang policy even '
            'when the browser asks for the other';
        test(name, () async {
          final _Res page = await _request(
            client,
            port,
            'GET',
            home,
            headers: <String, String>{
              if (accept != null) 'accept-language': accept,
            },
          );
          final RegExpMatch? tag = privacyTag.firstMatch(page.body);
          expect(tag, isNotNull,
              reason: 'no #privacy link. ${_repro(name)}. ${page.describe()}');
          final String href =
              RegExp(r'href="([^"]*)"').firstMatch(tag!.group(0)!)!.group(1)!;
          expect(
            href,
            '/privacy?lang=$lang',
            reason: 'home link for $lang. ${_repro(name)}. ${page.describe()}',
          );
          // Follow the link with the opposite browser preference.
          final _Res policy = await _request(
            client,
            port,
            'GET',
            href,
            headers: <String, String>{
              'accept-language': lang == 'ar' ? 'en' : 'ar',
            },
          );
          expect(policy.status, 200,
              reason: '${_repro(name)}. ${policy.describe()}');
          expect(
            _langOf(policy),
            lang,
            reason: 'following $href with the opposite Accept-Language must '
                'still give the $lang policy. ${_repro(name)}. '
                '${policy.describe()}',
          );
        });
      }
    });
  });
}
