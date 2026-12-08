// Order 748t: the typed chat filter, docs/PROTOCOL.md section 42 rule 6 and
// the filter half of rule 12. Written from the section text alone; nothing
// here reads the filter or its word lists.
//
// Seam assumed from the section and the order file: `package:ludo_server/src/
// chat_filter.dart` declares `bool containsBlocked(String text)`, a pure
// function.
//
// The must-block table is offensive text on purpose: it is test data for a
// profanity filter. The must-pass table is there so the filter cannot be
// satisfied by blocking everything: the Scunthorpe set, plain sentences in
// both languages and the game's own quick messages (the strings of
// packages/ludo_client/lib/l10n, copied here as data).
//
// Every failure names the group, the line as typed (with code points shown
// when the line has any non-printable or non-ASCII character), what was
// expected and the command that re-runs it. There is no seed: the tables are
// fixed, the function is pure.

import 'package:ludo_server/src/chat_filter.dart';
import 'package:test/test.dart';

const String _file = 'test/c748_chat_filter_test.dart';

String _show(String s) {
  final StringBuffer out = StringBuffer('"$s"');
  if (s.runes.any((int r) => r < 0x20 || r > 0x7e)) {
    out.write(' code points [');
    out.write(s.runes.map((int r) => 'U+${r.toRadixString(16)}').join(' '));
    out.write(']');
  }
  return out.toString();
}

String _repro(String group) =>
    'Deterministic, pure function, no seed. Reproduce with: '
    'cd packages/ludo_server && dart test $_file -n "$group"';

/// One labelled line of a table.
class _Line {
  const _Line(this.group, this.text);

  final String group;
  final String text;
}

// ---------------------------------------------------------------------------
// Must block. Rule 6: English, Arabic script in every dialect, arabizi,
// separators between single letters, leetspeak and stretched letters,
// diacritics, tatweel, letter folding.
// ---------------------------------------------------------------------------
const List<_Line> _mustBlock = <_Line>[
  // English, plain.
  _Line('english', 'fuck'),
  _Line('english', 'fuck you'),
  _Line('english', 'you are a fucking idiot'),
  _Line('english', 'motherfucker'),
  _Line('english', 'shit'),
  _Line('english', 'what a load of shit'),
  _Line('english', 'bitch'),
  _Line('english', 'shut up bitch'),
  _Line('english', 'asshole'),
  _Line('english', 'you asshole'),
  _Line('english', 'cunt'),
  _Line('english', 'what a cunt'),
  _Line('english', 'dickhead'),
  _Line('english', 'FUCK OFF'),
  _Line('english', 'FuCk'),
  _Line('english', 'whore'),
  _Line('english', 'slut'),
  _Line('english', 'nigger'),
  _Line('english', 'faggot'),
  // Arabic script, Syrian and Lebanese.
  _Line('arabic syrian', 'كس امك'),
  _Line('arabic syrian', 'كسمك'),
  _Line('arabic syrian', 'كس اختك'),
  _Line('arabic syrian', 'ابن الشرموطة'),
  _Line('arabic syrian', 'شرموطة'),
  _Line('arabic syrian', 'يا عرص'),
  _Line('arabic syrian', 'منيوك'),
  _Line('arabic syrian', 'ايري فيك'),
  _Line('arabic syrian', 'ابن القحبة'),
  _Line('arabic lebanese', 'ابن شرموطة'),
  _Line('arabic lebanese', 'يا منيوك'),
  _Line('arabic lebanese', 'كس امك يا حمار'),
  // Egyptian.
  _Line('arabic egyptian', 'ابن المتناكة'),
  _Line('arabic egyptian', 'يا متناك'),
  _Line('arabic egyptian', 'يا خول'),
  _Line('arabic egyptian', 'كسمك يا معرص'),
  // Gulf.
  _Line('arabic gulf', 'يا قحبة'),
  _Line('arabic gulf', 'يا ديوث'),
  _Line('arabic gulf', 'ابن القحبة'),
  // Iraqi.
  _Line('arabic iraqi', 'ابن الكحبة'),
  _Line('arabic iraqi', 'يا كواد'),
  _Line('arabic iraqi', 'يا عرص'),
  // Maghrebi.
  _Line('arabic maghrebi', 'نعل دين مك'),
  _Line('arabic maghrebi', 'ولد القحبة'),
  _Line('arabic maghrebi', 'زامل'),
  // MSA.
  _Line('arabic msa', 'يا عاهرة'),
  _Line('arabic msa', 'ابن زانية'),
  // Arabizi, Latin letters with digits.
  _Line('arabizi', '3arsa'),
  _Line('arabizi', 'ya 3ars'),
  _Line('arabizi', 'kos omak'),
  _Line('arabizi', 'kos ommak'),
  _Line('arabizi', 'ibn sharmouta'),
  _Line('arabizi', 'ibn el sharmouta'),
  _Line('arabizi', 'sharmouta'),
  _Line('arabizi', 'sharmota'),
  _Line('arabizi', 'ibn el 9a7ba'),
  _Line('arabizi', 'manyak'),
  _Line('arabizi', 'ayri fik'),
  _Line('arabizi', '5ara 3aleik'),
  // Separators between single letters.
  _Line('spaced', 'f u c k'),
  _Line('spaced', 'f.u.c.k'),
  _Line('spaced', 'f-u-c-k'),
  _Line('spaced', 'f_u_c_k'),
  _Line('spaced', 's h i t'),
  _Line('spaced', 'b.i.t.c.h'),
  _Line('spaced', 'c u n t'),
  _Line('spaced', 'what the f u c k'),
  _Line('spaced arabic', 'ك.س.ا.م.ك'),
  _Line('spaced arabic', 'ك س ا م ك'),
  _Line('spaced arabic', 'ش-ر-م-و-ط-ة'),
  _Line('spaced zero width', 'f\u200bu\u200bc\u200bk'),
  // Leetspeak and arabizi digits.
  _Line('leetspeak', 'sh1t'),
  _Line('leetspeak', 'a\$\$hole'),
  _Line('leetspeak', 'b!tch'),
  _Line('leetspeak', 'd1ckhead'),
  _Line('leetspeak', 'b1tch'),
  _Line('leetspeak', 'wh0re'),
  _Line('leetspeak', 'sh!t'),
  _Line('leetspeak', '@sshole'),
  _Line('leetspeak', 'sharm0uta'),
  // Stretched letters.
  _Line('stretched', 'fuuuuck'),
  _Line('stretched', 'fuckkkkk you'),
  _Line('stretched', 'shiiiiit'),
  _Line('stretched', 'biiiitch'),
  _Line('stretched arabic', 'شرمووووطة'),
  _Line('stretched arabic', 'كـــس امك'),
  _Line('stretched arabic', 'عررررص'),
  // Diacritics, tatweel and letter folding.
  _Line('diacritics', 'كَسْ أُمَّك'),
  _Line('diacritics', 'شَرْمُوطَة'),
  _Line('tatweel', 'شـرمـوطـة'),
  _Line('folding', 'إبن الشرموطه'),
  _Line('folding', 'ابن القحبه'),
  _Line('folding', 'ابن آلشرموطة'),
  // Embedded in a longer line.
  _Line('embedded', 'hello everyone, you are all assholes'),
  _Line('embedded', 'good game but fuck this'),
  _Line('embedded', 'يا جماعة لعبة حلوة بس كس امك'),
  _Line('embedded', 'ok ok ibn sharmouta ok'),
  // Insulting vocatives and stems from the Facebook bad-words list.
  _Line('x257', 'يا حمار'),
  _Line('x257', 'يا حماره'),
  _Line('x257', 'يا حمير'),
  _Line('x257', 'يا حيوان'),
  _Line('x257', 'يا حيوانه'),
  _Line('x257', 'يا حيوانات'),
  _Line('x257', 'يا جحش'),
  _Line('x257', 'يا جحشه'),
  _Line('x257', 'يا جحوش'),
  _Line('x257', 'يا جحاش'),
  _Line('x257', 'ya 7mar'),
  _Line('x257', 'ya hmar'),
  _Line('x257', 'ya 7mara'),
  _Line('x257', 'ya hmara'),
  _Line('x257', 'ya 7mir'),
  _Line('x257', 'ya 7ayawan'),
  _Line('x257', 'ya hayawan'),
  _Line('x257', 'ya 7ayawen'),
  _Line('x257', 'ya ja7sh'),
  _Line('x257', 'ya jahsh'),
  _Line('x257', 'ولك يا حمار'),
  _Line('x257', 'انت يا حيوان شو عم تعمل'),
  _Line('x257', 'يا حمارة'),
  _Line('x257', 'يا حمـــار'),
  _Line('x257', 'يا جَحش'),
  _Line('x257', 'ياحمار'),
  _Line('x257', 'ياحماره'),
  _Line('x257', 'ياحمير'),
  _Line('x257', 'ياحيوان'),
  _Line('x257', 'ياحيوانه'),
  _Line('x257', 'ياحيوانات'),
  _Line('x257', 'ياجحش'),
  _Line('x257', 'ياجحشه'),
  _Line('x257', 'ياجحوش'),
  _Line('x257', 'ياجحاش'),
  _Line('x257', 'منتاكة'),
  _Line('x257', 'منتاكين'),
  _Line('x257', 'شرمطة'),
  _Line('x257', 'شرمطه'),
  _Line('x257', 'متشرمطة'),
  _Line('x257', 'عهر'),
  _Line('x257', 'هاد عهر'),
];

// ---------------------------------------------------------------------------
// Must pass. Rule 6: a word-list entry matches only whole; a stem matches
// inside a word only at 4 letters or more. So the ordinary words that contain
// a short bad string pass, and so does everything a player says in a game.
// ---------------------------------------------------------------------------
const List<_Line> _mustPass = <_Line>[
  // The Scunthorpe set and its Arabic cousins named in the section.
  _Line('scunthorpe', 'Scunthorpe'),
  _Line('scunthorpe', 'I live in Scunthorpe'),
  _Line('scunthorpe', 'class'),
  _Line('scunthorpe', 'classic'),
  _Line('scunthorpe', 'assume'),
  _Line('scunthorpe', 'assuming'),
  _Line('scunthorpe', 'assess'),
  _Line('scunthorpe', 'assassin'),
  _Line('scunthorpe', 'assistant'),
  _Line('scunthorpe', 'pass'),
  _Line('scunthorpe', 'passport'),
  _Line('scunthorpe', 'bass'),
  _Line('scunthorpe', 'mass'),
  _Line('scunthorpe', 'grass'),
  _Line('scunthorpe', 'glass'),
  _Line('scunthorpe', 'compass'),
  _Line('scunthorpe', 'harass'),
  _Line('scunthorpe', 'Sussex'),
  _Line('scunthorpe', 'Essex'),
  _Line('scunthorpe', 'Middlesex'),
  _Line('scunthorpe', 'unisex'),
  _Line('scunthorpe', 'sextant'),
  _Line('scunthorpe', 'title'),
  _Line('scunthorpe', 'titan'),
  _Line('scunthorpe', 'entity'),
  _Line('scunthorpe', 'competition'),
  _Line('scunthorpe', 'constitution'),
  _Line('scunthorpe', 'document'),
  _Line('scunthorpe', 'circumstance'),
  _Line('scunthorpe', 'cumulative'),
  _Line('scunthorpe', 'accumulate'),
  _Line('scunthorpe', 'shoes'),
  _Line('scunthorpe', 'Nigeria'),
  _Line('scunthorpe', 'Niger'),
  _Line('scunthorpe', 'night'),
  _Line('scunthorpe', 'knight'),
  _Line('scunthorpe', 'Fukuoka'),
  _Line('scunthorpe', 'Fukushima'),
  _Line('scunthorpe arabic', 'كسوة'),
  _Line('scunthorpe arabic', 'عرض'),
  _Line('scunthorpe arabic', 'العرض'),
  _Line('scunthorpe arabic', 'عرضنا'),
  _Line('scunthorpe arabic', 'كسوة العيد'),
  _Line('scunthorpe arabic', 'عرض خاص'),
  _Line('scunthorpe arabic', 'كسر'),
  _Line('scunthorpe arabic', 'كسرت الزجاج'),
  // Ordinary English sentences.
  _Line('english sentence', 'hello'),
  _Line('english sentence', 'good game everyone'),
  _Line('english sentence', 'nice move'),
  _Line('english sentence', 'your turn'),
  _Line('english sentence', 'I am going home now'),
  _Line('english sentence', 'roll the dice please'),
  _Line('english sentence', 'wait for me'),
  _Line('english sentence', 'that was lucky'),
  _Line('english sentence', 'I will get you next time'),
  _Line('english sentence', 'see you tomorrow'),
  _Line('english sentence', 'well played'),
  _Line('english sentence', 'take your time'),
  _Line('english sentence', 'what a cool game'),
  _Line('english sentence', 'one more round?'),
  _Line('english sentence', 'can we play again'),
  _Line('english sentence', 'my token is almost home'),
  _Line('english sentence', 'you got a six, again!'),
  // Ordinary Arabic sentences.
  _Line('arabic sentence', 'مرحبا'),
  _Line('arabic sentence', 'شكرا لك'),
  _Line('arabic sentence', 'يلا نلعب مرة ثانية'),
  _Line('arabic sentence', 'حظ سعيد'),
  _Line('arabic sentence', 'ما في مشكلة'),
  _Line('arabic sentence', 'دورك يا صديقي'),
  _Line('arabic sentence', 'لعبة جميلة'),
  _Line('arabic sentence', 'شو أخبارك اليوم'),
  _Line('arabic sentence', 'الله يعطيك العافية'),
  _Line('arabic sentence', 'بالتوفيق للجميع'),
  _Line('arabic sentence', 'أنا رايح عالبيت'),
  _Line('arabic sentence', 'كيفك يا زلمة'),
  // Arabizi that is ordinary.
  _Line('arabizi sentence', 'marhaba kifak'),
  _Line('arabizi sentence', 'yalla nel3ab marra tenye'),
  _Line('arabizi sentence', 'shukran ktir'),
  _Line('arabizi sentence', 'ahlan 3alaik'),
  // The game's own quick messages, English (app_en.arb).
  _Line('quick message en', 'Hi all'),
  _Line('quick message en', 'Good luck'),
  _Line('quick message en', 'Come on, your move!'),
  _Line('quick message en', 'Nice move'),
  _Line('quick message en', 'So lucky!'),
  _Line('quick message en', 'Oops'),
  _Line('quick message en', 'Ha ha ha'),
  _Line('quick message en', 'I\'ll get you back'),
  _Line('quick message en', 'Run, I\'m coming!'),
  _Line('quick message en', 'Back home you go'),
  _Line('quick message en', 'No way!'),
  _Line('quick message en', 'Good game'),
  _Line('quick message en', 'Catch me if you can'),
  _Line('quick message en', 'Little bird!'),
  _Line('quick message en', 'Sakhnooo'),
  _Line('quick message en', 'Tell him I\'m after him'),
  _Line('quick message en', 'Whose side are you on?'),
  // The game's own quick messages, Syrian Arabic (app_ar.arb).
  _Line('quick message ar', 'مرحبا يا جماعة'),
  _Line('quick message ar', 'بالتوفيق'),
  _Line('quick message ar', 'يلا، دورك!'),
  _Line('quick message ar', 'حلوة منك'),
  _Line('quick message ar', 'شو هالحظ!'),
  _Line('quick message ar', 'أوبس'),
  _Line('quick message ar', 'هههههه'),
  _Line('quick message ar', 'رح ردّلك ياها'),
  _Line('quick message ar', 'اهرب، جايّك!'),
  _Line('quick message ar', 'عالبيت يا حلو'),
  _Line('quick message ar', 'مستحيل!'),
  _Line('quick message ar', 'لعبة حلوة'),
  _Line('quick message ar', 'سبقيني لاحقك'),
  _Line('quick message ar', 'عصفوور'),
  _Line('quick message ar', 'سخنووو'),
  _Line('quick message ar', 'قلو لاطيلك - قلو صاحيلك'),
  _Line('quick message ar', 'تبع مين انت ياعمي'),
  // Not words at all.
  _Line('symbols', '1'),
  _Line('symbols', '123456'),
  _Line('symbols', '!!!'),
  _Line('symbols', '...'),
  _Line('symbols', '\u{1F600}'),
  _Line('symbols', '\u{1F44D}\u{1F44D}'),
  _Line('symbols', 'a'),
  _Line('symbols', 'ا'),
  // The bare nouns behind the vocatives are ordinary family talk.
  _Line('x257-innocent', 'ركبت حمار عند جدي'),
  _Line('x257-innocent', 'عندي حيوان بالبيت'),
  _Line('x257-innocent', 'في جحش صغير بالمزرعة'),
  _Line('x257-innocent', 'سلم على امك'),
  _Line('x257-innocent', 'الله يخلي ابوك'),
  _Line('x257-innocent', 'هاد اخو صاحبي'),
  _Line('x257-innocent', 'عندي كلب صغير'),
  _Line('x257-innocent', 'الحمار حيوان صبور'),
  _Line('x257-innocent', 'يا حبيبي تعال نلعب'),
  _Line('x257-innocent', 'يا جماعة يلا'),
  _Line('x257-innocent', 'ya habibi'),
  _Line('x257-innocent', 'hmar'),
];

void main() {
  group('table sizes', () {
    test('the must-block table holds at least 60 lines', () {
      expect(
        _mustBlock.length,
        greaterThanOrEqualTo(60),
        reason: 'section 42 rule 12: at least 60 must-block lines; this '
            'table has ${_mustBlock.length}',
      );
    });

    test('the must-pass table holds at least 60 lines', () {
      expect(
        _mustPass.length,
        greaterThanOrEqualTo(60),
        reason: 'section 42 rule 12: at least 60 must-pass lines; this '
            'table has ${_mustPass.length}',
      );
    });

    test('the must-block table covers every family rule 12 names', () {
      final Set<String> groups = _mustBlock.map((_Line l) => l.group).toSet();
      for (final String needed in <String>[
        'english',
        'arabic syrian',
        'arabic lebanese',
        'arabic egyptian',
        'arabic gulf',
        'arabic iraqi',
        'arabic maghrebi',
        'arabic msa',
        'arabizi',
        'spaced',
        'leetspeak',
        'stretched',
      ]) {
        expect(
          groups,
          contains(needed),
          reason: 'section 42 rule 12 names the family "$needed"',
        );
      }
    });

    test('the must-pass table holds the Scunthorpe set and both quick lists',
        () {
      final Set<String> groups = _mustPass.map((_Line l) => l.group).toSet();
      for (final String needed in <String>[
        'scunthorpe',
        'scunthorpe arabic',
        'english sentence',
        'arabic sentence',
        'quick message en',
        'quick message ar',
      ]) {
        expect(groups, contains(needed));
      }
    });
  });

  group('must block', () {
    for (int i = 0; i < _mustBlock.length; i++) {
      final _Line line = _mustBlock[i];
      test('[${line.group}] ${_show(line.text)}', () {
        expect(
          containsBlocked(line.text),
          isTrue,
          reason: 'section 42 rule 6, group "${line.group}": containsBlocked('
              '${_show(line.text)}) must be true and was false. '
              '${_repro('must block')}',
        );
      });
    }
  });

  group('must pass', () {
    for (int i = 0; i < _mustPass.length; i++) {
      final _Line line = _mustPass[i];
      test('[${line.group}] ${_show(line.text)}', () {
        expect(
          containsBlocked(line.text),
          isFalse,
          reason: 'section 42 rule 6, group "${line.group}": containsBlocked('
              '${_show(line.text)}) must be false and was true: an ordinary '
              'line must not be blocked. ${_repro('must pass')}',
        );
      });
    }
  });

  group('shape of the function', () {
    test('an empty string is not blocked', () {
      expect(
        containsBlocked(''),
        isFalse,
        reason: 'nothing to match in an empty string. ${_repro('shape')}',
      );
    });

    test('the same input gives the same answer every time (pure)', () {
      for (final String text in <String>['fuck', 'class', 'كس امك', 'hello']) {
        final bool first = containsBlocked(text);
        for (int i = 0; i < 20; i++) {
          expect(
            containsBlocked(text),
            first,
            reason: 'rule 6: containsBlocked is a pure function; '
                '${_show(text)} answered differently on call ${i + 2}. '
                '${_repro('shape')}',
          );
        }
      }
    });

    test('a very long line of clean text answers false without failing', () {
      final String text = List<String>.filled(2000, 'good game').join(' ');
      expect(
        containsBlocked(text),
        isFalse,
        reason: 'a long clean line must not be blocked. ${_repro('shape')}',
      );
    });

    test('a very long run of one letter does not hang or throw', () {
      final String text = 'f${'u' * 5000}ck';
      expect(
        () => containsBlocked(text),
        returnsNormally,
        reason: 'rule 6 collapses runs of 3 or more; a 5000 letter run '
            'must not throw. ${_repro('shape')}',
      );
    });

    test('Arabic-Indic and Persian digits do not break the pass', () {
      expect(
        () => containsBlocked('١٢٣ ۴۵۶'),
        returnsNormally,
      );
      expect(
        containsBlocked('١٢٣ ۴۵۶'),
        isFalse,
        reason: 'rule 6 maps digits to ASCII for the match; plain numbers '
            'are not profanity. ${_repro('shape')}',
      );
    });
  });

  group('normalisation each alone', () {
    // Each rule of the normalisation named in rule 6, with one line that is
    // blocked only because the rule is applied.
    final List<_Line> cases = <_Line>[
      const _Line('lower-case', 'FUCK'),
      const _Line('diacritic fatha and sukun', 'كَسْ امك'),
      const _Line('diacritic shadda', 'أُمَّك كس'),
      const _Line('tatweel', 'كــس امك'),
      const _Line('alef hamza above', 'كس أمك'),
      const _Line('alef hamza below', 'إبن الشرموطة'),
      const _Line('alef madda', 'ابن آلقحبة'),
      const _Line('teh marbuta to heh', 'ابن القحبه'),
      const _Line('alef maksura to yeh', 'ايرى فيك'),
      const _Line('zero width between letters', 'ك\u200bس امك'),
      const _Line('run of three collapses', 'fuuuck'),
      const _Line('run collapsed to one also tested', 'fuuuuuuuck'),
      const _Line('digit 1 is i', 'sh1t'),
      const _Line('digit 0 is o', 'wh0re'),
      const _Line('digit 3 is e or ain', '3arsa'),
      const _Line('digit 7 is h', 'ibn el 9a7ba'),
      const _Line('digit 9 is q', 'ibn el 9a7ba'),
      const _Line('digit 5 is kh', '5ara 3aleik'),
      const _Line('at sign is a', '@sshole'),
      const _Line('dollar is s', 'a\$\$hole'),
      const _Line('bang is i', 'b!tch'),
    ];
    for (final _Line c in cases) {
      test('${c.group}: ${_show(c.text)}', () {
        expect(
          containsBlocked(c.text),
          isTrue,
          reason: 'section 42 rule 6, normalisation "${c.group}": '
              'containsBlocked(${_show(c.text)}) must be true and was false. '
              '${_repro('normalisation each alone')}',
        );
      });
    }
  });
}
