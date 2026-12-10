// The page at `/v/<game_id>`, docs/VERIFY.md section 5. Modelled on
// link_pages.dart and privacy_page.dart: every function here is pure, reads
// nothing at request time, and the caller (`wire_server.dart`) builds and
// serves the result per request from the stored record string -- there is
// nothing here worth caching across requests the way those two files cache
// their one fixed document, because the record differs per game.
//
// [buildVerifyPageHtml] takes the stored record as a string, not as a
// decoded map, because the page has to embed exactly what `/v/<id>.json`
// serves -- byte for byte the same value a checker fetching the `.json`
// route would see. It is decoded here only to pull out the handful of
// values the human-readable tables need; the embedded `<script
// type="application/json">` block holds the original string, untouched
// apart from the `<` guard described below.
//
// C-396: the page now picks a language -- `en` or `ar` -- and renders a
// full mirror of itself in the other script. [resolveVerifyLanguage] is the
// one place that decides which; everything downstream of it just renders
// the language it was told. The two render branches below are kept apart
// on purpose rather than built from one interpolated template: the English
// branch is still the exact wording `buildVerifyPageHtml` wrote before this
// contract, line break for line break, because a handful of English
// sentences are pinned verbatim by tests older than this file's Arabic
// half, and folding both languages through one shared template invites a
// future edit to drift one language's wrapping onto the other's.

import 'dart:convert';

import 'ruleset.dart';
import 'verify_record.dart' show verifyRecordFormatDerived;

const HtmlEscape _escaper = HtmlEscape();

const String _sourceUrl = 'https://github.com/sam27697/ludo';

/// C-542: the page names a seat by its colour, the way the board does. One
/// row per seat index 0..3, in the order of `LudoColors.seats` in the
/// client theme (`packages/ludo_client/lib/src/theme.dart`); a test reads
/// that file as text so this table cannot drift from the board. The record
/// keeps the seat as an integer and so does `data-seat` below.
class _SeatColour {
  const _SeatColour(this.hex, this.en, this.ar);

  final String hex;
  final String en;
  final String ar;
}

const List<_SeatColour> _seatColours = <_SeatColour>[
  _SeatColour('#D32F2F', 'Red', 'الأحمر'),
  _SeatColour('#388E3C', 'Green', 'الأخضر'),
  _SeatColour('#FBC02D', 'Yellow', 'الأصفر'),
  _SeatColour('#1976D2', 'Blue', 'الأزرق'),
];

/// What a seat reads as: a small decorative swatch, then the colour word in
/// the page language -- colour is never the only signal. The 1 px dark
/// border keeps yellow visible on the page background. A value that is not
/// an integer in 0..3 (the record format allows only those; this is
/// defence) prints escaped as it is, with no swatch.
String _seatMarkup(Object? seat, {required bool isAr}) {
  if (seat is int && seat >= 0 && seat < _seatColours.length) {
    final _SeatColour colour = _seatColours[seat];
    return '<span aria-hidden="true" style="display:inline-block;'
        'width:0.8em;height:0.8em;background:${colour.hex};'
        'border:1px solid #1a1a1a;margin-inline-end:0.3em;'
        'vertical-align:middle"></span>${isAr ? colour.ar : colour.en}';
  }
  return _esc(seat);
}

/// Decision 4's lead line, English. A plain Dart constant rather than text
/// written straight into the template below so that wrapping this comment
/// block (or the template itself) for line length can never fold a stray
/// newline into the middle of the sentence -- the adjacent string literals
/// below concatenate with nothing inserted between them.
const String _enLeadLine =
    'Every roll of this game is verifiable: the server committed to '
    'all of them before the game began, and this page checks each one '
    'in your browser.';

/// C-613: what the page says where JavaScript is off and nothing is
/// checked. A constant for the same reason as [_enLeadLine].
const String _enNoscriptLine =
    'This page checks the rolls with JavaScript, which is off in this '
    'browser. The checks below can also be run with verify.py.';

/// Default language for every caller that does not ask for one -- today's
/// English, unchanged.
const String defaultVerifyLanguage = 'en';

/// Picks the page's language per C-396 decision 1: an explicit `lang` entry
/// in [query] wins outright when it is exactly `ar` or `en`; any other
/// value there (including absent) is treated as if no query parameter had
/// been given at all, and the choice falls through to [acceptLanguageHeader]
/// -- the highest-`q` tag whose primary subtag (the part before the first
/// `-`, compared case-insensitively) is `ar` or `en`, ties broken by
/// whichever such tag appeared first in the header. A tag weighted `q=0`
/// (RFC 9110 section 12.4.2), however it is written (`q=0`, `q=0.000`,
/// `Q=0` -- the parameter name is matched case-insensitively), is "not
/// acceptable" and is dropped before the highest-`q` tag is picked. With no
/// query match and no acceptable tag left in the header, English.
String resolveVerifyLanguage({
  required Map<String, String> query,
  required String? acceptLanguageHeader,
}) {
  final String? queryLang = query['lang'];
  if (queryLang == 'ar' || queryLang == 'en') {
    return queryLang!;
  }
  return _languageFromAcceptLanguage(acceptLanguageHeader);
}

class _AcceptedTag {
  _AcceptedTag(this.primary, this.q, this.order);

  final String primary;
  final double q;
  final int order;
}

String _languageFromAcceptLanguage(String? header) {
  if (header == null) {
    return defaultVerifyLanguage;
  }
  final List<_AcceptedTag> accepted = <_AcceptedTag>[];
  int order = 0;
  for (final String rawEntry in header.split(',')) {
    final String entry = rawEntry.trim();
    if (entry.isEmpty) {
      continue;
    }
    final List<String> parts = entry.split(';');
    final String tag = parts[0].trim();
    if (tag.isEmpty) {
      continue;
    }
    final String primary = tag.split('-').first.toLowerCase();
    if (primary != 'ar' && primary != 'en') {
      continue;
    }
    double q = 1.0;
    for (final String param in parts.skip(1)) {
      final String trimmed = param.trim();
      final int eq = trimmed.indexOf('=');
      if (eq == -1) {
        continue;
      }
      if (trimmed.substring(0, eq).trim().toLowerCase() != 'q') {
        continue;
      }
      final double? parsed = double.tryParse(trimmed.substring(eq + 1).trim());
      if (parsed != null) {
        q = parsed;
      }
    }
    if (q == 0) {
      // RFC 9110 section 12.4.2: a weight of q=0 means "not acceptable",
      // not merely the lowest-ranked candidate -- drop the tag entirely
      // rather than let it win a tie-break or survive as a fallback.
      continue;
    }
    accepted.add(_AcceptedTag(primary, q, order));
    order++;
  }
  if (accepted.isEmpty) {
    return defaultVerifyLanguage;
  }
  accepted.sort((_AcceptedTag a, _AcceptedTag b) {
    final int byQ = b.q.compareTo(a.q);
    if (byQ != 0) {
      return byQ;
    }
    return a.order.compareTo(b.order);
  });
  return accepted.first.primary;
}

/// Builds the page for a game whose stored record is [recordJson] -- the
/// exact string `VerifyStore.load` returned. Readable with JavaScript off:
/// every table below is rendered from the record server-side, and the two
/// "not checked" check columns and the summary line are the only things
/// `/v/verify.js` fills in afterwards. [language] is whatever
/// [resolveVerifyLanguage] picked; anything other than `'ar'` renders
/// English, so a caller that never heard of this contract keeps compiling
/// and keeps getting the English page it always got.
String buildVerifyPageHtml(
  String recordJson, {
  String language = defaultVerifyLanguage,
}) {
  final bool isAr = language == 'ar';
  final Map<String, Object?> record =
      jsonDecode(recordJson) as Map<String, Object?>;

  final String gameId = record['game_id'] as String;
  final String finishedAt = record['finished_at'] as String;
  final Object? winner = record['winner'];
  final String chainCommit = record['chain_commit'] as String;
  final Object? chainLength = record['chain_length'];
  final List<Object?> seeds = record['seeds'] as List<Object?>;
  final List<Object?> rolls = record['rolls'] as List<Object?>;

  final String ltrAttr = isAr ? ' dir="ltr"' : '';
  final String notCheckedCell = isAr ? 'لم يُفحص' : 'not checked';

  // C-619: the text of each column's `th` in the page language, repeated as
  // `data-label` on every cell under it. On a phone the tables stop being
  // tables and every row becomes a block; the label is how a cell still says
  // what it is once the header row is gone. Keep these in step with the
  // `th` text in the two templates below.
  final String labelPlayer = isAr ? 'اللاعب' : 'Player';
  final String labelSeed = isAr ? 'البذرة' : 'Seed';
  final String labelOrigin = isAr ? 'المصدر' : 'Origin';
  const String labelK = 'k';
  final String labelDie = isAr ? 'النرد' : 'Die';
  final String labelReveal = isAr ? 'الكشف' : 'Reveal';
  final String labelChain = isAr ? 'فحص السلسلة' : 'Chain check';
  final String labelDieCheck = isAr ? 'فحص النرد' : 'Die check';

  // Section 34 item 6: a computer seat's entry carries `bot`, and the page
  // says so beside its name, in the page language.
  final String botWord = isAr ? 'كومبيوتر' : 'computer';
  final Set<Object?> botSeats = <Object?>{
    for (final Object? entry in seeds)
      if (entry is Map<String, Object?> && entry['bot'] is int) entry['seat'],
  };
  String seatName(Object? seat) =>
      _seatMarkup(seat, isAr: isAr) +
      (botSeats.contains(seat) ? ' (${_esc(botWord)})' : '');
  final String winnerMarkup = seatName(winner);

  // docs/VERIFY.md section 1.1: in a format 2 record the game id and every
  // seed the server added follow from the chain commitment. A format 1
  // record does not show that, and the page says so.
  final bool derived = record['format'] == verifyRecordFormatDerived;
  final String formatLine = isAr
      ? (derived
          ? 'رقم اللعبة وكل بذرة أضافها الخادم محسوبة من تثبيت السلسلة.'
          : 'هذا السجل بالصيغة 1: رقم اللعبة وبذور الخادم فيه ليست محسوبة '
              'من تثبيت السلسلة، فهذه الصفحة لا تفحصها.')
      : (derived
          ? 'The game id and every seed the server added are worked out from '
              'the chain commitment.'
          : 'This record is format 1: its game id and the seeds the server '
              'added are not worked out from the chain commitment, so this '
              'page does not check them.');

  final StringBuffer seedRows = StringBuffer();
  for (final Object? entry in seeds) {
    final Map<String, Object?> seed = entry as Map<String, Object?>;
    final String origin = (seed['origin'] as String?) ?? '';
    final String originText = origin == 'player'
        ? (isAr ? 'اختارها هذا اللاعب' : 'chosen by this player')
        : (isAr
            ? (derived
                ? 'محسوبة من تثبيت السلسلة: هذا اللاعب لم يضف عشوائية من عنده'
                : 'سحبها الخادم: هذا اللاعب لم يضف عشوائية من عنده')
            : (derived
                ? 'worked out from the chain commitment: this player added '
                    'no randomness of their own'
                : 'drawn by the server: this player added no randomness of '
                    'their own'));
    seedRows
      ..write('<tr><td data-label="$labelPlayer" data-seat="')
      ..write(_esc(seed['seat']))
      ..write('">')
      ..write(seatName(seed['seat']))
      ..write('</td><td data-label="$labelSeed" class="hex"$ltrAttr>')
      ..write(_esc(seed['seed']))
      ..write('</td><td data-label="$labelOrigin">')
      ..write(_esc(originText))
      ..write('</td></tr>\n');
  }

  // docs/PROTOCOL.md section 28 rule 2 and docs/VERIFY.md section 1.1: the
  // roll numbers whose roll granted a yard release. Absent in a 2026-10
  // record, so such a page is byte for byte what it was.
  final Object? rawReleases = record['releases'];
  final Set<int> releaseKs = <int>{
    if (rawReleases is List<Object?>)
      for (final Object? k in rawReleases)
        if (k is int) k,
  };
  final String releaseLine = isAr
      ? 'ما طلع 6 بعشر رميات وكل القطع بالبيت: بتطلع قطعة وحدة (القاعدة 11r)'
      : 'No 6 for 10 rolls with every piece at home: one piece comes out '
          '(rule 11r)';

  // docs/PROTOCOL.md section 30 rule 7: under 2026-12 the line says what the
  // release did. A taken one is a roll in `grants`, a declined one a roll in
  // `declined`; a lapse is in `lapsed` and gets its own line; an offer in
  // none of the three ended unanswered and gets no line. A 2026-11 record keeps the line above.
  final bool shared = record['ruleset'] == ruleset202612;
  final Object? rawLapsed = record['lapsed'];
  final Set<int> lapsedKs = <int>{
    if (rawLapsed is List<Object?>)
      for (final Object? k in rawLapsed)
        if (k is int) k,
  };
  final Object? rawDeclined = record['declined'];
  final Set<int> declinedKs = <int>{
    if (rawDeclined is List<Object?>)
      for (final Object? k in rawDeclined)
        if (k is int) k,
  };
  final Object? rawGrants = record['grants'];
  final Set<int> grantedKs = <int>{
    if (rawGrants is List<Object?>)
      for (final Object? g in rawGrants)
        if (g is Map<String, Object?> && g['k'] is int) g['k']! as int,
  };
  final String takenLine = isAr
      ? 'ما طلع 6 بعشر رميات وكل القطع بالبيت: بتطلع قطعة ويخلص دوره، '
          'وكل واحد تاني بياخد 6.'
      : 'No 6 for 10 rolls with every piece at home: one piece comes out '
          'and the turn ends. Everyone else gets a six.';
  final String declinedLine = isAr
      ? 'ما طلع 6 بعشر رميات وكل القطع بالبيت: فضّل يبقي القطع بالبيت.'
      : 'No 6 for 10 rolls with every piece at home: the player kept the '
          'piece in the yard.';

  final String lapsedLine = isAr
      ? 'ما طلع 6 بعشر رميات وكل القطع بالبيت، بس ما قدرت تطلع ولا قطعة: '
          'الدور بيعدّي.'
      : 'No 6 for 10 rolls with every piece at home, but no piece could come '
          'out: the turn passes.';

  // The die cell is dir="ltr" on an ar page, so the Arabic line carries its
  // own direction instead of inheriting the cell's.
  final String rtlAttr = isAr ? ' dir="rtl"' : '';

  final StringBuffer rollRows = StringBuffer();
  for (final Object? entry in rolls) {
    final Map<String, Object?> roll = entry as Map<String, Object?>;
    final Object? k = roll['k'];
    final String kEsc = _esc(k);
    String? noteLine;
    if (k is int && releaseKs.contains(k)) {
      if (!shared) {
        noteLine = releaseLine;
      } else if (declinedKs.contains(k)) {
        noteLine = declinedLine;
      } else if (grantedKs.contains(k)) {
        noteLine = takenLine;
      } else if (lapsedKs.contains(k)) {
        noteLine = lapsedLine;
      }
    }
    final String releaseMarkup = noteLine != null
        ? '<br><span class="release-note"$rtlAttr data-release="$kEsc">'
            '${_esc(noteLine)}</span>'
        : '';
    rollRows
      ..write('<tr><td data-label="$labelK"$ltrAttr>')
      ..write(kEsc)
      ..write('</td><td data-label="$labelPlayer" data-seat="')
      ..write(_esc(roll['seat']))
      ..write('">')
      ..write(seatName(roll['seat']))
      ..write('</td><td data-label="$labelDie"$ltrAttr>')
      ..write(_esc(roll['die']))
      ..write(releaseMarkup)
      ..write('</td><td data-label="$labelReveal" class="reveal hex"$ltrAttr>')
      ..write(_esc(roll['reveal']))
      ..write('</td><td data-label="$labelChain" id="chain-')
      ..write(kEsc)
      ..write('">$notCheckedCell</td><td data-label="$labelDieCheck" id="die-')
      ..write(kEsc)
      ..write('">$notCheckedCell</td></tr>\n');
  }

  // The `<script type="application/json">` block below is not parsed as
  // HTML, so its content does not need HTML escaping -- it needs exactly
  // one guard instead: a literal "<" (byte 0x3c) could otherwise start a
  // "</script>" sequence inside a seed or a reveal and truncate the element
  // early. The standard fix, used the same way by every framework that
  // embeds JSON in a script tag, is to write "<" as the six-character JSON
  // unicode escape backslash, u, 0, 0, 3, c: a JSON parser reads it back as
  // the original character, but the browser's HTML tokenizer never sees the
  // byte 0x3c and so can never close the tag on it. The replacement string
  // below is deliberately split across two Dart string literals so the six
  // characters are never contiguous in this file -- at least one editing
  // tool on this box turns the contiguous form back into a literal "<",
  // which would make the guard a no-op again.
  final String scriptSafeRecordJson = recordJson.replaceAll('<', r'\u' '003c');

  if (isAr) {
    const String leadLine =
        'كل رمية في هذه اللعبة قابلة للتحقق: الخادم ثبّتها كلها قبل أن '
        'تبدأ اللعبة، وهذه الصفحة تفحص كل واحدة منها في متصفحك.';
    const String dataOk = 'تم التحقق: كل الرميات ({n}) سليمة';
    const String dataFail = 'فشل الفحص: {reason}.';
    const String reasonFormat = 'سجل اللعبة بصيغة لا تعرفها هذه الصفحة';
    const String reasonClientSeeds = 'بذور اللاعبين في السجل لا تتفق مع بعضها';
    const String reasonRollSequence = 'رميات السجل ناقصة أو بغير ترتيبها';
    const String reasonGameId = 'رقم اللعبة ليس الذي يعطيه تثبيت الخادم';
    const String reasonSeatSeed = 'بذرة أضافها الخادم ليست التي يعطيها تثبيته';
    const String reasonMismatch =
        'رمية واحدة على الأقل لا تطابق ما ثبّته الخادم';
    const String reasonError = 'تعذّر على هذا المتصفح إجراء الفحص';
    const String dataMatch = 'تم الفحص: مطابق';
    const String dataMismatch = 'تم الفحص: غير مطابق';
    const String notCheckedSummary = 'لم يتم التحقق بعد';
    const String noscriptLine =
        'تفحص هذه الصفحة الرميات بجافاسكربت، وهي معطلة في هذا المتصفح. '
        'يمكن أيضاً تشغيل الفحوص أدناه بـ verify.py.';
    const String proves2 =
        'ثبّت الخادم كل رميات هذه اللعبة قبل أن تبدأ، ولم يكن بإمكانه '
        'تغيير أي منها بعد ذلك.';
    const String proves3 =
        'بعد هذا التثبيت دُمجت بذور اللاعبين أنفسهم في كل رمية، فلم يكن '
        'بإمكان الخادم أن يختار النتائج التي يريدها.';
    const String proves4 = 'لم يُنشر سرّ أي رمية قبل أن تحدث.';
    const String notProves =
        'أن سرّ الخادم نفسه جاء من مصدر عشوائية جيد. الحل الوحيد لذلك '
        'منارة عشوائية من طرف ثالث أو نسخة خاضعة للتدقيق، ولا يوجد أي '
        'منهما هنا.';
    const String checkYourselfBody =
        'لا تأخذ كلام هذه الصفحة على أي مما سبق. شغّل الفحوص نفسها على '
        'جهازك، من الكود المنشور، دون الاعتماد على أي شيء من هذه الصفحة:';

    // `{time} UTC` is one ltr span. In this RTL paragraph the bidi
    // algorithm otherwise reorders the ISO timestamp, so the clock time
    // shows before the date. C-396 decision 2 names the UTC time for this.
    return '''
<!DOCTYPE html>
<html lang="ar" dir="rtl">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>التحقق من اللعبة ${_esc(gameId)} - ProveFair Ludo</title>
<style>
$_sharedStyle
</style>
</head>
<body>
<p class="lang-switch"><a href="?lang=en" id="lang-switch" class="switch" hreflang="en" lang="en">English</a></p>
<main class="card">
<div class="seats" aria-hidden="true"><span class="red"></span><span class="green"></span><span class="yellow"></span><span class="blue"></span></div>
<h1>اللعبة ${_esc(gameId)}</h1>
<p>$leadLine</p>
<p id="summary" data-ok="$dataOk" data-fail="$dataFail"
data-reason-format="$reasonFormat"
data-reason-client-seeds="$reasonClientSeeds"
data-reason-game-id="$reasonGameId"
data-reason-seat-seed="$reasonSeatSeed"
data-reason-roll-sequence="$reasonRollSequence"
data-reason-mismatch="$reasonMismatch"
data-reason-error="$reasonError">$notCheckedSummary</p>
<noscript><p>$noscriptLine</p></noscript>

<p>انتهت في <span dir="ltr">${_esc(finishedAt)} UTC</span>. الفائز: $winnerMarkup.</p>

<h2>ما الذي تثبته هذه الصفحة</h2>
<ul>
<li>$proves2</li>
<li>$proves3</li>
<li>$proves4</li>
</ul>

<h2>ما الذي لا تثبته</h2>
<ul>
<li>$notProves</li>
</ul>

<details id="proof">
<summary>اعرض كل رمية وطريقة التحقق منها بنفسك</summary>

<h2>التثبيت</h2>
<p>تثبيت السلسلة: <code class="hex"$ltrAttr>${_esc(chainCommit)}</code></p>
<p>طول السلسلة: <span$ltrAttr>${_esc(chainLength)}</span></p>
<p id="record-format">${_esc(formatLine)}</p>

<h2>البذور</h2>
<div class="table-scroll">
<table>
<thead><tr><th>اللاعب</th><th>البذرة</th><th>المصدر</th></tr></thead>
<tbody>
$seedRows</tbody>
</table>
</div>

<h2>الرميات</h2>
<div class="table-scroll">
<table id="rolls-table" data-match="$dataMatch" data-mismatch="$dataMismatch">
<thead><tr><th>k</th><th>اللاعب</th><th>النرد</th><th>الكشف</th>
<th>فحص السلسلة</th><th>فحص النرد</th></tr></thead>
<tbody>
$rollRows</tbody>
</table>
</div>

<h2>تحقق بنفسك</h2>
<p>$checkYourselfBody</p>
<p><code$ltrAttr>curl -sO https://provefair.app/v/verify.py &amp;&amp; python3
verify.py ${_esc(gameId)}</code></p>
<p>الكود: <a href="$_sourceUrl"$ltrAttr>$_sourceUrl</a></p>
</details>

<p>يُحفظ هذا السجل 90 يومًا بعد انتهاء اللعبة.</p>
</main>

<script type="application/json" id="record">$scriptSafeRecordJson</script>
<script src="/v/verify.js"></script>
</body>
</html>
''';
  }

  return '''
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Verify game ${_esc(gameId)} - ProveFair Ludo</title>
<style>
$_sharedStyle
</style>
</head>
<body>
<p class="lang-switch"><a href="?lang=ar" id="lang-switch" class="switch" hreflang="ar" lang="ar">العربية</a></p>
<main class="card">
<div class="seats" aria-hidden="true"><span class="red"></span><span class="green"></span><span class="yellow"></span><span class="blue"></span></div>
<h1>Game ${_esc(gameId)}</h1>
<p>$_enLeadLine</p>
<p id="summary" data-ok="checked: all {n} rolls verified" data-fail="Check failed: {reason}."
data-reason-format="this record is in a format this page does not know"
data-reason-client-seeds="the players' seeds in the record disagree with each other"
data-reason-game-id="the game id is not the one the server's commitment gives"
data-reason-seat-seed="a seed the server added is not the one its commitment gives"
data-reason-roll-sequence="the rolls in the record are missing or out of order"
data-reason-mismatch="at least one roll does not match what the server committed to"
data-reason-error="this browser could not run the check">not checked</p>
<noscript><p>$_enNoscriptLine</p></noscript>

<p>Finished ${_esc(finishedAt)} UTC. Winner: $winnerMarkup.</p>

<h2>What this proves</h2>
<ul>
<li>The server fixed every roll of this game before the game began, and
could not change any of them afterwards.</li>
<li>The players' own seeds were mixed into every roll after that
commitment, so the server could not have chosen the outcomes it wanted.</li>
<li>No roll's secret was published before that roll happened.</li>
</ul>

<h2>What this does not prove</h2>
<ul>
<li>That the server's own secret came from a good source of randomness. The
only fixes for that are a third-party randomness beacon or an audited
build, and neither is in place here.</li>
</ul>

<details id="proof">
<summary>Show every roll and how to check it yourself</summary>

<h2>Commitment</h2>
<p>Chain commitment: <code class="hex"$ltrAttr>${_esc(chainCommit)}</code></p>
<p>Chain length: <span$ltrAttr>${_esc(chainLength)}</span></p>
<p id="record-format">${_esc(formatLine)}</p>

<h2>Seeds</h2>
<div class="table-scroll">
<table>
<thead><tr><th>Player</th><th>Seed</th><th>Origin</th></tr></thead>
<tbody>
$seedRows</tbody>
</table>
</div>

<h2>Rolls</h2>
<div class="table-scroll">
<table id="rolls-table" data-match="checked: matches" data-mismatch="checked: does not match">
<thead><tr><th>k</th><th>Player</th><th>Die</th><th>Reveal</th>
<th>Chain check</th><th>Die check</th></tr></thead>
<tbody>
$rollRows</tbody>
</table>
</div>

<h2>Check it yourself</h2>
<p>Do not take this page's word for any of the above. Run the same checks
on your own machine, from the published source, with nothing borrowed from
this page:</p>
<p><code$ltrAttr>curl -sO https://provefair.app/v/verify.py &amp;&amp; python3
verify.py ${_esc(gameId)}</code></p>
<p>Source: <a href="$_sourceUrl"$ltrAttr>$_sourceUrl</a></p>
</details>

<p>This record is kept for 90 days after the game ends.</p>
</main>

<script type="application/json" id="record">$scriptSafeRecordJson</script>
<script src="/v/verify.js"></script>
</body>
</html>
''';
}

/// Builds the short page served for `/v/<id>` when [id] is well-formed but
/// no record exists for it, or when [id] is not well-formed at all -- the
/// two cases docs/VERIFY.md section 4 answers identically, since a route
/// that told the two apart would be telling a caller which ids are real.
/// [language] follows the same rule as [buildVerifyPageHtml].
String buildVerifyNotFoundHtml({String language = defaultVerifyLanguage}) {
  final bool isAr = language == 'ar';
  if (isAr) {
    return '''
<!DOCTYPE html>
<html lang="ar" dir="rtl">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>السجل غير موجود - ProveFair Ludo</title>
<style>
$_sharedNotFoundStyle
</style>
</head>
<body>
<p class="lang-switch"><a href="?lang=en" id="lang-switch" class="switch" hreflang="en" lang="en">English</a></p>
<main class="card">
<div class="seats" aria-hidden="true"><span class="red"></span><span class="green"></span><span class="yellow"></span><span class="blue"></span></div>
<h1>لا يوجد سجل بهذا المعرّف</h1>
<p>لا يوجد سجل تحقق بهذا المعرّف. تُحفظ السجلات 90 يومًا بعد انتهاء اللعبة التي تخصها.</p>
</main>
</body>
</html>
''';
  }

  return '''
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Record not found - ProveFair Ludo</title>
<style>
$_sharedNotFoundStyle
</style>
</head>
<body>
<p class="lang-switch"><a href="?lang=ar" id="lang-switch" class="switch" hreflang="ar" lang="ar">العربية</a></p>
<main class="card">
<div class="seats" aria-hidden="true"><span class="red"></span><span class="green"></span><span class="yellow"></span><span class="blue"></span></div>
<h1>No record for this id</h1>
<p>There is no verification record for this id. Records are kept for 90 days after the game they belong to ends.</p>
</main>
</body>
</html>
''';
}

/// The look both verify pages and the not-found page share with the room
/// page (`link_pages.dart`): the teal ground, one light card, the four seat
/// dots, and the language switch as a 3 rem tap target. [cardWidth] is the
/// card's max width, the one thing the pages disagree on.
String _cardStyle(String cardWidth) => '''
html {
  background: #0A3D38;
}
body {
  margin: 0;
  min-height: 100vh;
  box-sizing: border-box;
  padding: 1rem;
  background: linear-gradient(160deg, #0A3D38, #14665C);
  color: #0A2A27;
  font-family: $_pageFont;
  line-height: 1.5;
  overflow-wrap: anywhere;
}
.card {
  box-sizing: border-box;
  max-width: $cardWidth;
  margin: 0 auto;
  padding: 1.5rem 1.25rem;
  background: #F7FBFA;
  border-radius: 1.25rem;
  text-align: start;
}
.seats {
  display: flex;
  justify-content: center;
  gap: 0.5rem;
}
.seats span {
  width: 0.875rem;
  height: 0.875rem;
  border-radius: 50%;
}
.seats .red { background: #D32F2F; }
.seats .green { background: #388E3C; }
.seats .yellow { background: #FBC02D; }
.seats .blue { background: #1976D2; }
h1 {
  margin: 1rem 0 0.25rem;
  font-size: 1.5rem;
  line-height: 1.25;
}
.lang-switch {
  max-width: $cardWidth;
  margin: 0 auto;
  text-align: end;
}
.switch {
  display: inline-flex;
  align-items: center;
  min-height: 3rem;
  padding: 0 0.75rem;
  color: #F7FBFA;
}
.switch:focus-visible {
  outline: 3px solid #F7FBFA;
  outline-offset: 2px;
}''';

/// The page's body font stack. The narrow view's labels name it again because
/// a label inherits its cell's font, and the reveal cell is monospace.
const String _pageFont =
    '-apple-system, BlinkMacSystemFont, "Segoe UI", Roboto,\n'
    '    Helvetica, Arial, sans-serif';

/// Shared between both languages of [buildVerifyPageHtml]: nothing below
/// depends on text direction except `text-align: start`, which already
/// means "left in `ltr`, right in `rtl`" without a per-language rule --
/// `docs/VERIFY.md`'s "table cells aligned to the start side" for free.
///
/// A chain commitment or a seed is one long hex run, not a word, so it has
/// to be allowed to break anywhere. `anywhere` (not `break-word`) is the
/// value that also counts those breaks in a table's min-content width:
/// with `break-word` the seeds table still grows to the unbreakable seed
/// and sticks out past the phone.
///
/// C-618: that permission belongs to the hex alone. The body keeps it for
/// prose (a long game id in the heading still wraps), but every header and
/// every cell that is not `.hex` resets to `normal`, so a word never splits
/// mid-letter; each table sits in `.table-scroll` and scrolls inside the card
/// if its words cannot fit.
///
/// C-619: with C-618's word rules the six-column rolls table is wider than a
/// phone's card (315 px of table in a 273 px card at 360 px), and the column
/// that scrolled out of sight was "Die check", the one that carries the red
/// "does not match". Below 40 rem the two tables in `#proof` therefore stop
/// being tables: the header row is hidden and each body row becomes a bordered
/// block of cells, every cell led by its `data-label`. The hex cell (seed,
/// reveal) takes a line of its own after the rest of the row, so the short
/// cells sit together and only the hex wraps. Each cell is a flex box so the
/// label and the value keep their order by the cell's own direction: in Arabic
/// the label is at the right of its value, and a `dir="ltr"` cell, whose
/// start is the left, runs in reverse to put its label at the right too. The
/// label is #3E5E59, 6.8:1 against the #F7FBFA card and 7.1:1 against the
/// #FFFFFF row.
///
/// C-616: the table borders (#B7CFCB) and the `code` background (#E3EFEC)
/// are chosen for the light card. The verdict block is white; its three
/// text colours (#0A2A27, #1b5e20, #b3261e) each clear 4.5:1 against it.
final String _sharedStyle = '''
${_cardStyle('48rem')}
h2 {
  font-size: 1.05rem;
  margin-top: 1.5rem;
}
table {
  border-collapse: collapse;
  width: 100%;
  margin-top: 0.5rem;
  font-size: 0.9rem;
}
th, td {
  border: 1px solid #B7CFCB;
  padding: 0.3rem 0.5rem;
  text-align: start;
  vertical-align: top;
}
th, td:not(.hex) {
  overflow-wrap: normal;
  word-break: normal;
}
td.reveal {
  font-family: monospace;
}
.hex {
  overflow-wrap: anywhere;
  word-break: break-all;
}
.table-scroll {
  overflow-x: auto;
}
code {
  font-family: monospace;
  background: #E3EFEC;
  padding: 0.1rem 0.3rem;
}
#summary {
  margin: 1rem 0;
  padding: 0.75rem 1rem;
  background: #FFFFFF;
  border: 2px solid #5C7C77;
  border-radius: 0.75rem;
  font-size: 1.25rem;
  font-weight: 700;
}
.verify-ok {
  color: #1b5e20;
  border-color: #1b5e20;
}
.verify-fail {
  color: #b3261e;
  border-color: #b3261e;
  font-weight: bold;
}
#summary.verify-ok {
  border-color: #1b5e20;
}
#summary.verify-fail {
  border-color: #b3261e;
}
.verify-mismatch {
  color: #b3261e;
  font-weight: bold;
}
#proof {
  margin-top: 1.5rem;
}
#proof > summary {
  display: flex;
  align-items: center;
  justify-content: space-between;
  box-sizing: border-box;
  min-height: 3rem;
  padding: 0.5rem 1rem;
  border: 2px solid #0F6B5F;
  border-radius: 0.75rem;
  color: #0F6B5F;
  font-weight: 700;
  cursor: pointer;
  list-style: none;
}
#proof > summary::-webkit-details-marker {
  display: none;
}
#proof > summary::after {
  content: "+";
  margin-inline-start: 0.75rem;
}
#proof[open] > summary::after {
  content: "-";
}
#proof > summary:focus-visible {
  outline: 3px solid #1976D2;
  outline-offset: 2px;
}
@media (max-width: 40rem) {
  #proof thead {
    display: none;
  }
  #proof table,
  #proof tbody {
    display: block;
  }
  #proof tr {
    display: flex;
    flex-wrap: wrap;
    gap: 0.25rem 1rem;
    box-sizing: border-box;
    margin: 0 0 0.75rem;
    padding: 0.5rem 0.75rem;
    background: #FFFFFF;
    border: 1px solid #B7CFCB;
    border-radius: 0.5rem;
  }
  #proof td {
    display: flex;
    border-width: 0;
    padding: 0;
  }
  #proof td[dir="ltr"] {
    flex-direction: row-reverse;
  }
  #proof td::before {
    content: attr(data-label);
    flex: none;
    margin-inline-end: 0.4em;
    font-family: $_pageFont;
    color: #3E5E59;
    font-weight: 700;
    overflow-wrap: normal;
    word-break: normal;
    white-space: nowrap;
  }
  #proof td[dir="ltr"]::before {
    margin-inline-end: 0;
    margin-inline-start: 0.4em;
  }
  #proof td.hex {
    flex-basis: 100%;
    order: 1;
  }
}''';

final String _sharedNotFoundStyle = _cardStyle('28rem');

String _esc(Object? value) => _escaper.convert(value.toString());
