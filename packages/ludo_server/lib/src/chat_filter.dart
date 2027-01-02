// docs/PROTOCOL.md section 42 item 6: the typed chat filter.
//
// A pure function: no I/O, no clock, no state kept between calls. The word
// lists are data in chat_filter_words.dart; this file is the reading of them.
//
// The text is folded first (lower case, Arabic diacritics and tatweel gone,
// alef, yaa, taa marbuta, hamza carriers and the Persian letters folded,
// Arabic-Indic and Persian digits made ASCII, full-width, presentation-form
// and look-alike letters made plain, zero-width characters removed), then cut
// into words by script. A word is tested whole against the word lists and by
// substring against the stems (stems are at least 4 letters). Runs of one
// letter are shortened, runs of single letters written apart ("f u c k",
// "ك.س.ا.م.ك") are joined, and Latin words are read once as written and once
// with digits and symbols read as letters. Arabic written in Latin letters
// is read through a second fold that merges the spellings of one sound.
//
// Nothing here ever reports which entry matched.

import 'chat_filter_words.dart';

/// Whether [text] holds a word the typed chat refuses.
bool containsBlocked(String text) => _filter.matches(text);

final _Filter _filter = _Filter();

/// [text] after the fold described at the top of this file, for the names of
/// section 58 rule 8.
String foldText(String text) => _foldText(text);

/// [text] with digits and symbols read as letters, the plain leetspeak way.
String readLeet(String text) => _read(text, _readingLeet);

/// Section 42 item 1's character ban, for text that is not a typed line: true
/// when [text] holds a control character (U+0000-U+001F, U+007F-U+009F), a
/// bidi override or isolate (U+202A-U+202E, U+2066-U+2069), a zero-width
/// character (U+200B-U+200D, U+2060, U+FEFF) or an unpaired surrogate. Section
/// 48.2 item 2 uses it for the announcement.
bool hasBannedChatCharacter(String text) {
  for (final int r in text.runes) {
    if (r <= 0x1F ||
        (r >= 0x7F && r <= 0x9F) ||
        (r >= 0x202A && r <= 0x202E) ||
        (r >= 0x2066 && r <= 0x2069) ||
        (r >= 0x200B && r <= 0x200D) ||
        r == 0x2060 ||
        r == 0xFEFF ||
        (r >= 0xD800 && r <= 0xDFFF)) {
      return true;
    }
  }
  return false;
}

// ---------------------------------------------------------------------------
// Folding.

const int _minStemLength = 4;

/// Combining marks (accents, and the dot a capital dotted I leaves behind).
bool _isCombiningMark(int r) => r >= 0x0300 && r <= 0x036F;

/// Characters removed outright: Arabic marks, tatweel, hamza on its own,
/// zero-width and direction controls, soft hyphen.
bool _isDropped(int r) =>
    (r >= 0x064B && r <= 0x065F) ||
    r == 0x0670 ||
    r == 0x0640 ||
    r == 0x0621 ||
    (r >= 0x200B && r <= 0x200F) ||
    (r >= 0x202A && r <= 0x202E) ||
    (r >= 0x2060 && r <= 0x2064) ||
    (r >= 0x2066 && r <= 0x2069) ||
    r == 0x061C ||
    r == 0xFEFF ||
    r == 0x00AD ||
    _isCombiningMark(r);

const Map<int, String> _arabicFold = <int, String>{
  0x0623: 'ا', // alef with hamza above
  0x0625: 'ا', // alef with hamza below
  0x0622: 'ا', // alef with madda
  0x0671: 'ا', // alef wasla
  0x0649: 'ي', // alef maksura
  0x0629: 'ه', // taa marbuta
  0x0624: 'و', // waw with hamza
  0x0626: 'ي', // yaa with hamza
  0x06A9: 'ك', // keheh
  0x06CC: 'ي', // farsi yeh
  0x06D2: 'ي', // yeh barree
  0x06AF: 'ك', // gaf, read as kaf
  0x06A4: 'ف', // veh
  0x06A8: 'ف', // qaf with dot above
  0x067E: 'ب', // peh
  0x0686: 'ك', // tcheh, Iraqi kaf
  0x06A7: 'ق', // qaf with dot above
  0x06BE: 'ه', // heh doachashmee
  0x06C1: 'ه', // heh goal
  0x06C3: 'ه', // teh marbuta goal
  0x06D5: 'ه', // ae
};

// Arabic presentation forms B: (first code point, forms in the block, base).
const List<(int, int, String)> _presentationForms = <(int, int, String)>[
  (0xFE80, 1, ''),
  (0xFE81, 2, 'ا'),
  (0xFE83, 2, 'ا'),
  (0xFE85, 2, 'و'),
  (0xFE87, 2, 'ا'),
  (0xFE89, 4, 'ي'),
  (0xFE8D, 2, 'ا'),
  (0xFE8F, 4, 'ب'),
  (0xFE93, 2, 'ه'),
  (0xFE95, 4, 'ت'),
  (0xFE99, 4, 'ث'),
  (0xFE9D, 4, 'ج'),
  (0xFEA1, 4, 'ح'),
  (0xFEA5, 4, 'خ'),
  (0xFEA9, 2, 'د'),
  (0xFEAB, 2, 'ذ'),
  (0xFEAD, 2, 'ر'),
  (0xFEAF, 2, 'ز'),
  (0xFEB1, 4, 'س'),
  (0xFEB5, 4, 'ش'),
  (0xFEB9, 4, 'ص'),
  (0xFEBD, 4, 'ض'),
  (0xFEC1, 4, 'ط'),
  (0xFEC5, 4, 'ظ'),
  (0xFEC9, 4, 'ع'),
  (0xFECD, 4, 'غ'),
  (0xFED1, 4, 'ف'),
  (0xFED5, 4, 'ق'),
  (0xFED9, 4, 'ك'),
  (0xFEDD, 4, 'ل'),
  (0xFEE1, 4, 'م'),
  (0xFEE5, 4, 'ن'),
  (0xFEE9, 4, 'ه'),
  (0xFEED, 2, 'و'),
  (0xFEEF, 2, 'ي'),
  (0xFEF1, 4, 'ي'),
  (0xFEF5, 8, 'لا'),
];

String? _presentationBase(int r) {
  if (r < 0xFE80 || r > 0xFEFC) {
    return null;
  }
  for (final (int first, int count, String base) in _presentationForms) {
    if (r >= first && r < first + count) {
      return base;
    }
  }
  return null;
}

final Map<int, String> _latinFold = _buildLatinFold();

Map<int, String> _buildLatinFold() {
  final Map<int, String> map = <int, String>{};
  void add(String letters, String plain) {
    for (final int r in letters.runes) {
      map[r] = plain;
    }
  }

  add('àáâãäåāăąǎ', 'a');
  add('çćĉċč', 'c');
  add('ďđ', 'd');
  add('èéêëēĕėęě', 'e');
  add('ĝğġģ', 'g');
  add('ĥħ', 'h');
  add('ìíîïĩīĭįıǐ', 'i');
  add('ĵ', 'j');
  add('ķ', 'k');
  add('ĺļľŀł', 'l');
  add('ñńņň', 'n');
  add('òóôõöøōŏőǒ', 'o');
  add('ŕŗř', 'r');
  add('śŝşš', 's');
  add('ţťŧ', 't');
  add('ùúûüũūŭůűųǔ', 'u');
  add('ŵ', 'w');
  add('ýÿŷ', 'y');
  add('źżž', 'z');
  map[0x00DF] = 'ss';
  map[0x00E6] = 'ae';
  map[0x0153] = 'oe';
  // Cyrillic and Greek letters that read as Latin ones.
  add('а', 'a');
  add('в', 'b');
  add('е', 'e');
  add('к', 'k');
  add('м', 'm');
  add('н', 'h');
  add('о', 'o');
  add('р', 'p');
  add('с', 'c');
  add('т', 't');
  add('у', 'y');
  add('х', 'x');
  add('і', 'i');
  add('ѕ', 's');
  add('ј', 'j');
  add('ο', 'o');
  add('α', 'a');
  add('ν', 'v');
  return map;
}

bool _isArabicLetter(int c) =>
    (c >= 0x0621 && c <= 0x064A) || (c >= 0x066E && c <= 0x06D3);

bool _isLatinChar(int c) =>
    (c >= 0x61 && c <= 0x7A) ||
    (c >= 0x30 && c <= 0x39) ||
    c == 0x40 ||
    c == 0x24 ||
    c == 0x21;

bool _isLatinLetter(int c) => c >= 0x61 && c <= 0x7A;

/// Folds [input] as described at the top of the file.
String _foldText(String input) {
  final StringBuffer out = StringBuffer();
  for (final int original in input.toLowerCase().runes) {
    int r = original;
    if (r >= 0xFF01 && r <= 0xFF5E) {
      r -= 0xFEE0;
    }
    if (_isDropped(r)) {
      continue;
    }
    if (r >= 0x0660 && r <= 0x0669) {
      out.writeCharCode(0x30 + (r - 0x0660));
      continue;
    }
    if (r >= 0x06F0 && r <= 0x06F9) {
      out.writeCharCode(0x30 + (r - 0x06F0));
      continue;
    }
    final String? presentation = _presentationBase(r);
    if (presentation != null) {
      out.write(presentation);
      continue;
    }
    final String? arabic = _arabicFold[r];
    if (arabic != null) {
      out.write(arabic);
      continue;
    }
    final String? latin = _latinFold[r];
    if (latin != null) {
      out.write(latin);
      continue;
    }
    out.writeCharCode(r);
  }
  return out.toString();
}

bool _hasRun(String s, int length) {
  int run = 1;
  for (int i = 1; i < s.length; i++) {
    if (s.codeUnitAt(i) == s.codeUnitAt(i - 1)) {
      run++;
      if (run >= length) {
        return true;
      }
    } else {
      run = 1;
    }
  }
  return false;
}

/// Shortens every run of [minRun] or more equal characters to [to].
String _collapse(String s, int minRun, int to) {
  if (s.length < minRun) {
    return s;
  }
  final StringBuffer out = StringBuffer();
  int i = 0;
  while (i < s.length) {
    int j = i + 1;
    while (j < s.length && s.codeUnitAt(j) == s.codeUnitAt(i)) {
      j++;
    }
    final int length = j - i;
    final int keep = length >= minRun ? to : length;
    for (int k = 0; k < keep; k++) {
      out.writeCharCode(s.codeUnitAt(i));
    }
    i = j;
  }
  return out.toString();
}

final RegExp _vowelRun = RegExp(r'([aio])\1+');

/// The second fold for Arabic written in Latin letters: one entry stands for
/// the spellings of one sound (kus, kos, koss; sharmouta, sharmota; qa7ba,
/// 9a7ba; khara, 5ara; charmouta, sharmouta).
String _arabiziFold(String s) {
  String t = s
      .replaceAll('kh', '5')
      .replaceAll('gh', '8')
      .replaceAll('ch', 'sh')
      .replaceAll('q', '9')
      .replaceAll('ou', 'o')
      .replaceAll('u', 'o')
      .replaceAll('ee', 'i')
      .replaceAll('e', 'i');
  t = t.replaceAllMapped(_vowelRun, (Match m) => m[1]!);
  return t;
}

String _identity(String s) => s;

// Digits and symbols read as letters, for the Latin pass only. The first map
// follows section 42 item 6 (arabizi digits); the second is plain leetspeak.
const Map<String, String> _readingArabizi = <String, String>{
  '0': 'o',
  '1': 'i',
  '2': 'a',
  '3': 'e',
  '4': 'a',
  '5': 'kh',
  '6': 't',
  '7': 'h',
  '8': 'gh',
  '9': 'q',
  '@': 'a',
  r'$': 's',
  '!': 'i',
};

const Map<String, String> _readingLeet = <String, String>{
  '0': 'o',
  '1': 'i',
  '3': 'e',
  '4': 'a',
  '5': 's',
  '7': 't',
  '8': 'b',
  '9': 'g',
  '@': 'a',
  r'$': 's',
  '!': 'i',
};

String _read(String s, Map<String, String> map) {
  final StringBuffer out = StringBuffer();
  for (int i = 0; i < s.length; i++) {
    final String ch = s[i];
    out.write(map[ch] ?? ch);
  }
  return out.toString();
}

String _stripSymbols(String s) =>
    s.replaceAll('!', '').replaceAll('@', '').replaceAll(r'$', '');

/// The readings of one Latin word: as written, with digits and symbols read
/// as letters in the two ways, with the symbols dropped, and without a
/// leading at sign (a mention).
Set<String> _latinReadings(String t) {
  final Set<String> out = <String>{t};
  bool hasLetter = false;
  bool hasSymbol = false;
  for (int i = 0; i < t.length; i++) {
    final int c = t.codeUnitAt(i);
    if (_isLatinLetter(c)) {
      hasLetter = true;
    } else if (c != 0x2A) {
      hasSymbol = true;
    }
  }
  if (hasLetter && hasSymbol) {
    out
      ..add(_read(t, _readingArabizi))
      ..add(_read(t, _readingLeet))
      ..add(_stripSymbols(t));
    if (t.startsWith('@') && t.length > 1) {
      out.add(t.substring(1));
      out.add(_read(t.substring(1), _readingLeet));
    }
  }
  out.remove('');
  return out;
}

// ---------------------------------------------------------------------------
// Arabic clitics.

const List<String> _strongPrefixes = <String>[
  'ال',
  'وال',
  'بال',
  'كال',
  'فال',
  'لل',
  'ولل',
  'يا',
  'ويا',
];

const List<String> _weakPrefixes = <String>['و', 'ف', 'ب', 'ل', 'ك'];

/// [word] with one attached prefix taken off, in each way that leaves enough
/// of a word behind. A two-letter entry is only ever reached through a strong
/// prefix, so a weak prefix cannot turn an ordinary word into one.
List<String> _arabicStrips(String word) {
  final List<String> out = <String>[];
  for (final String p in _strongPrefixes) {
    if (word.startsWith(p) && word.length - p.length >= 2) {
      out.add(word.substring(p.length));
    }
  }
  for (final String p in _weakPrefixes) {
    if (word.startsWith(p) && word.length - p.length >= 3) {
      out.add(word.substring(p.length));
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// One language family's lists, compiled.

class _Family {
  _Family({
    required this.arabic,
    required String Function(String) fold,
    required Set<String> wordList,
    required Set<String> stemList,
    required Set<String> phraseList,
  }) : _fold = fold {
    for (final String raw in wordList) {
      _addWord(fold(_foldText(raw)));
    }
    for (final String raw in stemList) {
      final String stem = fold(_foldText(raw));
      if (stem.length < _minStemLength) {
        throw StateError('chat filter stem shorter than $_minStemLength');
      }
      stems.add(stem);
      final String shortStem = _collapse(stem, 2, 1);
      if (shortStem != stem && shortStem.length >= _minStemLength) {
        stems1.add(shortStem);
      }
    }
    for (final String raw in phraseList) {
      final List<String> parts = _foldText(raw)
          .split(' ')
          .where((String p) => p.isNotEmpty)
          .map(fold)
          .toList();
      if (parts.length < 2) {
        throw StateError('chat filter phrase of fewer than two words');
      }
      phrases.add(parts);
      _addWord(parts.join());
    }
  }

  final bool arabic;
  final String Function(String) _fold;
  final Set<String> words = <String>{};

  /// Entries with every run of equal letters shortened, used only for a word
  /// that was itself stretched (three or more of one letter in a row).
  final Set<String> words1 = <String>{};
  final List<String> stems = <String>[];
  final List<String> stems1 = <String>[];
  final List<List<String>> phrases = <List<String>>[];

  void _addWord(String word) {
    words.add(word);
    final String shortWord = _collapse(word, 2, 1);
    if (shortWord != word) {
      words1.add(shortWord);
    }
  }

  /// Every shape of [candidate] a phrase word may be compared in.
  Set<String> shapes(String candidate) {
    final String n = _fold(candidate);
    final Set<String> out = <String>{
      n,
      _collapse(n, 3, 2),
      _collapse(n, 3, 1),
      _collapse(n, 2, 1),
    };
    if (arabic) {
      for (final String s in List<String>.of(out)) {
        for (final String stripped in _arabicStrips(s)) {
          out.add(stripped);
          out.addAll(_arabicStrips(stripped));
        }
      }
    }
    out.remove('');
    return out;
  }

  /// Whether one word, in any of the [candidates] readings, is a listed word
  /// or holds a listed stem.
  bool hits(Iterable<String> candidates) {
    for (final String candidate in candidates) {
      final String n = _fold(candidate);
      if (n.isEmpty) {
        continue;
      }
      final String two = _collapse(n, 3, 2);
      final String one = _collapse(n, 3, 1);
      final String full = _collapse(n, 2, 1);
      final bool stretched = _hasRun(n, 3);
      final Set<String> readings = <String>{n, two, one};
      for (final String x in <String>{...readings, full}) {
        if (words.contains(x)) {
          return true;
        }
        if (arabic) {
          for (final String stripped in _arabicStrips(x)) {
            if (words.contains(stripped)) {
              return true;
            }
            for (final String again in _arabicStrips(stripped)) {
              if (words.contains(again)) {
                return true;
              }
            }
          }
        }
      }
      if (stretched) {
        if (words1.contains(full)) {
          return true;
        }
        if (arabic) {
          for (final String stripped in _arabicStrips(full)) {
            if (words1.contains(stripped)) {
              return true;
            }
          }
        }
      }
      for (final String x in readings) {
        for (final String stem in stems) {
          if (x.contains(stem)) {
            return true;
          }
        }
      }
      if (stretched) {
        for (final String stem in stems1) {
          if (full.contains(stem)) {
            return true;
          }
        }
      }
    }
    return false;
  }

  /// Whether the words, each given as its set of [shapes], hold a phrase.
  bool holdsPhrase(List<Set<String>> forms) {
    for (final List<String> phrase in phrases) {
      for (int i = 0; i + phrase.length <= forms.length; i++) {
        bool all = true;
        for (int j = 0; j < phrase.length; j++) {
          if (!forms[i + j].contains(phrase[j])) {
            all = false;
            break;
          }
        }
        if (all) {
          return true;
        }
      }
    }
    return false;
  }
}

// ---------------------------------------------------------------------------
// Words of the text.

class _Tok {
  _Tok(this.text, this.arabic, this.start, this.end);
  final String text;
  final bool arabic;
  final int start;
  final int end;
}

List<_Tok> _tokenize(String s) {
  final List<_Tok> out = <_Tok>[];
  final int n = s.length;
  int i = 0;
  while (i < n) {
    final int c = s.codeUnitAt(i);
    if (_isArabicLetter(c)) {
      int j = i;
      while (j < n && _isArabicLetter(s.codeUnitAt(j))) {
        j++;
      }
      out.add(_Tok(s.substring(i, j), true, i, j));
      i = j;
    } else if (_isLatinChar(c)) {
      int j = i;
      while (j < n) {
        final int d = s.codeUnitAt(j);
        if (_isLatinChar(d)) {
          j++;
          continue;
        }
        if (d == 0x2A) {
          int k = j;
          while (k < n && s.codeUnitAt(k) == 0x2A) {
            k++;
          }
          if (k < n && _isLatinChar(s.codeUnitAt(k))) {
            j = k;
            continue;
          }
        }
        break;
      }
      int a = i;
      int b = j;
      while (a < b && s.codeUnitAt(a) == 0x21) {
        a++;
      }
      while (b > a && s.codeUnitAt(b - 1) == 0x21) {
        b--;
      }
      if (a < b) {
        out.add(_Tok(s.substring(a, b), false, a, b));
      }
      i = j;
    } else {
      i++;
    }
  }
  return out;
}

/// A word of one letter (or one digit or symbol standing for a letter).
bool _isSingle(_Tok t) {
  if (t.text.length != 1) {
    return false;
  }
  if (t.arabic) {
    return true;
  }
  final int c = t.text.codeUnitAt(0);
  return _isLatinLetter(c) ||
      (c >= 0x30 && c <= 0x39) ||
      c == 0x40 ||
      c == 0x24;
}

const String _joiners = " ._-*,'`·•’|/";

/// Whether only separators, and few of them, lie between [a] and [b].
bool _joins(String s, _Tok a, _Tok b) {
  final int length = b.start - a.end;
  if (length > 3) {
    return false;
  }
  for (int i = a.end; i < b.start; i++) {
    if (!_joiners.contains(s[i])) {
      return false;
    }
  }
  return true;
}

const int _maxGroup = 60;

// ---------------------------------------------------------------------------
// The filter.

class _Filter {
  _Filter()
      : arabic = _Family(
          arabic: true,
          fold: _identity,
          wordList: chatWordsArabic,
          stemList: chatStemsArabic,
          phraseList: chatPhrasesArabic,
        ),
        english = _Family(
          arabic: false,
          fold: _identity,
          wordList: chatWordsEnglish,
          stemList: chatStemsEnglish,
          phraseList: chatPhrasesEnglish,
        ),
        arabizi = _Family(
          arabic: false,
          fold: _arabiziFold,
          wordList: chatWordsArabizi,
          stemList: chatStemsArabizi,
          phraseList: chatPhrasesArabizi,
        ) {
    for (final String raw in <String>{
      ...chatWordsEnglish,
      ...chatStemsEnglish
    }) {
      final String w = _foldText(raw);
      _wildcardWords.putIfAbsent(w.length, () => <String>[]).add(w);
    }
  }

  final _Family arabic;
  final _Family english;
  final _Family arabizi;
  final Map<int, List<String>> _wildcardWords = <int, List<String>>{};

  bool matches(String text) {
    final String folded = _foldText(text);
    final List<_Tok> toks = _tokenize(folded);
    if (toks.isEmpty) {
      return false;
    }
    for (final _Tok t in toks) {
      if (_wordHit(t.text, t.arabic)) {
        return true;
      }
    }
    final List<_Tok> merged = <_Tok>[];
    int i = 0;
    while (i < toks.length) {
      int j = i + 1;
      if (_isSingle(toks[i])) {
        while (j < toks.length &&
            _isSingle(toks[j]) &&
            toks[j].arabic == toks[i].arabic &&
            _joins(folded, toks[j - 1], toks[j])) {
          j++;
        }
      }
      if (j - i >= 2) {
        final int end = j - i > _maxGroup ? i + _maxGroup : j;
        final List<String> letters = <String>[
          for (int k = i; k < end; k++) toks[k].text,
        ];
        final bool isArabic = toks[i].arabic;
        // The run as a whole, and the run less one letter at either end (a
        // word spelled apart right after a one letter word: "u a s s").
        for (int lo = 0; lo <= 1; lo++) {
          for (int hi = 0; hi <= 1; hi++) {
            final int from = lo;
            final int to = letters.length - hi;
            if (to - from >= 2) {
              if (_wordHit(letters.sublist(from, to).join(), isArabic)) {
                return true;
              }
            }
          }
        }
        merged.add(
          _Tok(letters.join(), isArabic, toks[i].start, toks[end - 1].end),
        );
        i = end;
        // A group longer than the cap goes on as further groups.
        continue;
      }
      merged.add(toks[i]);
      i = j;
    }
    return _phraseHit(merged);
  }

  bool _wordHit(String word, bool isArabic) {
    if (isArabic) {
      return arabic.hits(<String>[word]);
    }
    if (word.contains('*') && _wildcardHit(word)) {
      return true;
    }
    final Set<String> readings = _latinReadings(word);
    return english.hits(readings) || arabizi.hits(readings);
  }

  bool _wildcardHit(String word) {
    int fixed = 0;
    for (int i = 0; i < word.length; i++) {
      if (_isLatinLetter(word.codeUnitAt(i))) {
        fixed++;
      }
    }
    if (fixed < 2) {
      return false;
    }
    final List<String>? candidates = _wildcardWords[word.length];
    if (candidates == null) {
      return false;
    }
    for (final String entry in candidates) {
      bool same = true;
      for (int i = 0; i < word.length; i++) {
        final int c = word.codeUnitAt(i);
        if (c != 0x2A && c != entry.codeUnitAt(i)) {
          same = false;
          break;
        }
      }
      if (same) {
        return true;
      }
    }
    return false;
  }

  bool _phraseHit(List<_Tok> toks) {
    if (toks.length < 2) {
      return false;
    }
    final List<Set<String>> ar = <Set<String>>[];
    final List<Set<String>> en = <Set<String>>[];
    final List<Set<String>> az = <Set<String>>[];
    for (final _Tok t in toks) {
      if (t.arabic) {
        ar.add(arabic.shapes(t.text));
        en.add(<String>{});
        az.add(<String>{});
      } else {
        final Set<String> readings = _latinReadings(t.text);
        final Set<String> plain = <String>{};
        final Set<String> folded = <String>{};
        for (final String r in readings) {
          plain.addAll(english.shapes(r));
          folded.addAll(arabizi.shapes(r));
        }
        ar.add(<String>{});
        en.add(plain);
        az.add(folded);
      }
    }
    return arabic.holdsPhrase(ar) ||
        english.holdsPhrase(en) ||
        arabizi.holdsPhrase(az);
  }
}
