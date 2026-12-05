// Unit proof for order 749 (X249), normalizeSayText and the constants of
// lib/src/typed_chat.dart. Written from work/ludo/orders/749-x249-typed-chat-
// client.md and docs/PROTOCOL.md section 42 rule 1 alone; the implementation
// has not been read. The file does not compile on a tree without
// lib/src/typed_chat.dart; that is the expected failing arm until the
// integrated branch.
//
// Symbols assumed: normalizeSayText, kSayMaxCodePoints, SayKind (values in the
// order the order lists them) from package:ludo_client/src/typed_chat.dart.
//
// Ambiguity, not invented around: section 42 says whitespace runs collapse and
// also that a newline is BAD_FIELD. Only U+0020 runs and the newline case are
// asserted; tab, vertical tab, form feed and NEL are not asserted either way.

import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/typed_chat.dart';

import 'support/c749_harness.dart';

String _hex(int cp) =>
    'U+${cp.toRadixString(16).toUpperCase().padLeft(4, '0')}';

void _rejects(String raw, String scenario) {
  expect(
    normalizeSayText(raw),
    isNull,
    reason:
        '$scenario: expected null (not sendable) for raw input with code '
        'units ${raw.codeUnits.map((int c) => c.toRadixString(16)).toList()}; '
        'section 42 rule 1',
  );
}

void _accepts(String raw, String expected, String scenario) {
  expect(
    normalizeSayText(raw),
    expected,
    reason:
        '$scenario: expected the collapsed text "$expected" for raw input '
        'with code units ${raw.codeUnits.map((int c) => c.toRadixString(16)).toList()}',
  );
}

void main() {
  test('constants: kSayMaxCodePoints is 80', () {
    expect(kSayMaxCodePoints, 80);
  });

  test('SayKind has exactly the six kinds the order names', () {
    expect(SayKind.values.map((SayKind k) => k.name).toList(), <String>[
      'admitted',
      'rateLimited',
      'blocked',
      'muted',
      'unavailable',
      'failed',
    ]);
  });

  group('empty after trim', () {
    for (final String raw in <String>['', ' ', '    ', '          ']) {
      test('"${raw.length} spaces" is null', () {
        _rejects(raw, 'empty after trim');
      });
    }
  });

  group('length in code points, counted after collapse', () {
    test('exactly 80 ASCII passes, 81 does not', () {
      _accepts('a' * 80, 'a' * 80, '80 ascii');
      _rejects('a' * 81, '81 ascii');
    });

    test('1 passes', () {
      _accepts('a', 'a', 'one char');
    });

    test('an emoji is one code point: 80 emoji pass, 81 do not', () {
      const String e = '\u{1F600}';
      expect(e.length, 2, reason: 'fixture: a surrogate pair');
      _accepts(e * 80, e * 80, '80 emoji (160 UTF-16 units)');
      _rejects(e * 81, '81 emoji');
    });

    test('79 letters and one emoji are 80', () {
      _accepts('a' * 79 + '\u{1F600}', 'a' * 79 + '\u{1F600}', '79 + emoji');
      _rejects('a' * 80 + '\u{1F600}', '80 + emoji');
    });

    test('Arabic letters count one each: 80 pass, 81 do not', () {
      _accepts('س' * 80, 'س' * 80, '80 arabic');
      _rejects('س' * 81, '81 arabic');
    });

    test('the limit is measured after trim and collapse, not before', () {
      _accepts('  ${'a' * 80}   ', 'a' * 80, '80 padded by spaces');
      // 39 + 1 + 40 = 80 after collapse, 39 + 12 + 40 = 91 before.
      _accepts(
        '${'a' * 39}${' ' * 12}${'b' * 40}',
        '${'a' * 39} ${'b' * 40}',
        'collapse brings 91 down to 80',
      );
      // 40 + 1 + 40 = 81 after collapse.
      _rejects('${'a' * 40}${' ' * 12}${'b' * 40}', 'collapse leaves 81');
    });
  });

  group('whitespace', () {
    test('trims both ends', () {
      _accepts('   hello   ', 'hello', 'trim');
    });
    test('collapses runs of spaces to one', () {
      _accepts('a  b', 'a b', 'two spaces');
      _accepts('a     b      c', 'a b c', 'many spaces');
    });
    test('a single space between words is untouched', () {
      _accepts('good luck', 'good luck', 'single space');
    });
    test('an inner newline is not sendable', () {
      _rejects('a\nb', 'newline');
      _rejects('a\r\nb', 'crlf');
      _rejects('a\rb', 'carriage return');
    });
  });

  group('control characters', () {
    // Whitespace-like members of the range are left out (see the header).
    const Set<int> whitespaceLike = <int>{0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x85};
    for (final int cp in <int>[
      for (int i = 0x00; i <= 0x1F; i++) i,
      for (int i = 0x7F; i <= 0x9F; i++) i,
    ]) {
      if (whitespaceLike.contains(cp)) {
        continue;
      }
      test('${_hex(cp)} in the middle is null', () {
        _rejects('a${String.fromCharCode(cp)}b', 'control ${_hex(cp)}');
      });
    }
    test('NUL at either end is null (trim must not hide it)', () {
      _rejects('\u0000hi', 'leading NUL');
      _rejects('hi\u0000', 'trailing NUL');
    });
    test(
      'DEL and the C1 edge: U+007F and U+009F rejected, U+0080 rejected',
      () {
        _rejects('x\u007Fx', 'DEL');
        _rejects('x\u0080x', 'U+0080');
        _rejects('x\u009Fx', 'U+009F');
      },
    );
    test('the neighbours just outside the ranges are fine', () {
      _accepts('x~x', 'x~x', 'U+007E');
      _accepts('x¡x', 'x¡x', 'U+00A1');
    });
  });

  group('bidi overrides and isolates', () {
    for (final int cp in <int>[
      0x202A, 0x202B, 0x202C, 0x202D, 0x202E, //
      0x2066, 0x2067, 0x2068, 0x2069,
    ]) {
      test('${_hex(cp)} inside, leading and trailing is null', () {
        final String c = String.fromCharCode(cp);
        _rejects('a${c}b', 'bidi ${_hex(cp)} inside');
        _rejects('${c}ab', 'bidi ${_hex(cp)} leading');
        _rejects('ab$c', 'bidi ${_hex(cp)} trailing');
      });
    }
    test('the marks LRM and RLM are not on the list and pass', () {
      _accepts('a${cp(0x200E)}b', 'a${cp(0x200E)}b', 'LRM');
      _accepts('a${cp(0x200F)}b', 'a${cp(0x200F)}b', 'RLM');
    });
  });

  group('zero-width characters', () {
    for (final int cp in <int>[0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF]) {
      test('${_hex(cp)} inside, leading and trailing is null', () {
        final String c = String.fromCharCode(cp);
        _rejects('a${c}b', 'zero width ${_hex(cp)} inside');
        _rejects('${c}ab', 'zero width ${_hex(cp)} leading');
        _rejects('ab$c', 'zero width ${_hex(cp)} trailing');
      });
    }
    test('a zero width joiner cannot smuggle an emoji sequence', () {
      _rejects(
        '\u{1F468}${cp(0x200D)}\u{1F469}${cp(0x200D)}\u{1F467}',
        'family sequence',
      );
    });
    test('a line made only of a forbidden char is null', () {
      _rejects(cp(0x200B), 'only ZWSP');
      _rejects('   ${cp(0x202E)}   ', 'only RLO between spaces');
    });
  });

  group('text is returned as typed, apart from trim and collapse', () {
    test('case is kept', () {
      _accepts('HeLLo ThErE', 'HeLLo ThErE', 'case');
    });
    test('Arabic with diacritics and tatweel is kept', () {
      const String s = 'مَرْحباــ';
      _accepts(s, s, 'arabic marks');
    });
    test('mixed Arabic and Latin is kept in order', () {
      const String s = 'GG يا صديقي 123';
      _accepts(s, s, 'mixed script');
    });
    test('punctuation and digits are kept', () {
      _accepts('ok?! 1+1=2 (yes) #1 @you', 'ok?! 1+1=2 (yes) #1 @you', 'ascii');
    });
    test('a single code point line passes', () {
      _accepts('\u{1F44D}', '\u{1F44D}', 'thumb');
    });
  });

  group('idempotence', () {
    for (final String raw in <String>[
      '  a   b  ',
      'hello',
      'a' * 80,
      'مرحبا   يا',
      '${'a' * 39}${' ' * 12}${'b' * 40}',
    ]) {
      test('normalising twice equals once for ${raw.length} units', () {
        final String? once = normalizeSayText(raw);
        expect(once, isNotNull, reason: 'fixture: sendable');
        expect(normalizeSayText(once!), once);
      });
    }
  });
}
