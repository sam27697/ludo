// Order 736t: unit tests of `GeoCountryTable` against `docs/PROTOCOL.md`
// section 39 items 1 and 2, written from the section and the interfaces of
// order 736, not from the implementation.
//
// The fixture is `test/fixtures/geo/country_fixture.csv`, hand written, with
// documentation ranges and made-up two-letter codes. Its good rows, in file
// order (a "good" row has three columns, two addresses that parse and a code
// of two ASCII letters in either case, item 1; the ZZ row is good and never
// answers, item 2):
//
//   192.0.2.0        - 192.0.2.255        AA
//   198.51.100.0     - 198.51.100.255     BB
//   (malformed: two columns, 198.51.101.0 - 198.51.101.255)
//   203.0.113.0      - 203.0.113.255      CC
//   (malformed: start is not an address, "not.an.ip")
//   203.0.115.0      - 203.0.115.255      ZZ
//   203.0.116.0      - 203.0.116.255      dd
//   (malformed: code of three letters, 203.0.117.0 - 203.0.117.255 USA)
//   2001:db8::       - 2001:db8::ffff     EE
//   2001:db8:1::     - 2001:db8:1::ffff   FF
//   2001:db8:2:0:8000:: - 2001:db8:2:0:ffff::   II  (low half has its top bit set)
//   f000::           - f000::ffff         HH  (high half has its top bit set)
//
// That is nine good rows. A lower-case two-letter code loads and is stored
// upper case; a code of any other shape (USA) is a malformed row, skipped
// and not counted (item 1, ruling of commit 79610dd).
//
// The gzipped twin is written in `setUp` with `dart:io`'s `gzip` into a
// temporary directory, so no binary is committed.
//
// Every case is deterministic: no clock, no randomness, no sockets. A failure
// names the probe and the command that re-runs it.

import 'dart:io';

import 'package:ludo_server/src/geo_country.dart';
import 'package:test/test.dart';

const String _file = 'test/c736_geo_country_test.dart';

/// Relative to the package root, or to the repository root when the runner
/// starts there, as CI does.
String get _fixturePath {
  const String local = 'test/fixtures/geo/country_fixture.csv';
  return File(local).existsSync() ? local : 'packages/ludo_server/$local';
}

/// The number of good rows in the fixture, see the table above.
const int _goodRows = 9;

String _repro(String probe) =>
    'probe: "$probe". Deterministic, no seed. Re-run from packages/ludo_server: '
    'dart test $_file -N "<test name>"';

/// Every (address, expected code) pair the fixture answers, null for no
/// answer. Shared by the single-table cases and the plain-versus-gzip case.
const Map<String, String?> _probes = <String, String?>{
  // IPv4, first / middle / last of a range.
  '192.0.2.0': 'AA',
  '192.0.2.128': 'AA',
  '192.0.2.255': 'AA',
  '198.51.100.0': 'BB',
  '198.51.100.77': 'BB',
  '198.51.100.255': 'BB',
  '203.0.113.0': 'CC',
  '203.0.113.255': 'CC',
  // One past the end and one before the start.
  '192.0.3.0': null,
  '192.0.1.255': null,
  '198.51.101.0': null,
  '203.0.114.0': null,
  // Inside gaps.
  '10.0.0.1': null,
  '198.51.99.255': null,
  '255.255.255.255': null,
  '0.0.0.0': null,
  // Rows whose code never answers.
  '203.0.115.5': null,
  '203.0.117.5': null,
  // Lower-case code row.
  '203.0.116.5': 'DD',
  // IPv6.
  '2001:db8::': 'EE',
  '2001:db8::8000': 'EE',
  '2001:db8::ffff': 'EE',
  '2001:db8::1:0': null,
  '2001:db7:ffff:ffff:ffff:ffff:ffff:ffff': null,
  '2001:db8:1::': 'FF',
  '2001:db8:1::ffff': 'FF',
  '2001:db8:1::1:0': null,
  '2001:DB8::1': 'EE',
  // Unsigned comparison of both 64-bit halves.
  '2001:db8:2:0:9000::1': 'II',
  '2001:db8:2:0:8000::': 'II',
  '2001:db8:2:0:ffff::': 'II',
  '2001:db8:2:0:7fff:ffff:ffff:ffff': null,
  '2001:db8:2::1': null,
  'f000::1': 'HH',
  'f000::': 'HH',
  'f000::ffff': 'HH',
  'f000::1:0': null,
  '::1': null,
  '::': null,
  // IPv4-mapped IPv6 is the IPv4 address.
  '::ffff:192.0.2.10': 'AA',
  '::ffff:198.51.100.20': 'BB',
  '::ffff:10.0.0.1': null,
  '::ffff:203.0.113.0': 'CC',
  '::ffff:192.0.3.0': null,
  // Input that is not an address.
  'unknown': null,
  '': null,
  'garbage': null,
  '999.1.1.1': null,
  '1.2.3': null,
  '1.2.3.4.5': null,
  '192.0.2.10/24': null,
  ' ': null,
};

GeoCountryTable _fixture() {
  final File f = File(_fixturePath);
  if (!f.existsSync()) {
    throw TestFailure(
        'fixture $_fixturePath not found from ${Directory.current.path}; '
        'run from packages/ludo_server');
  }
  return GeoCountryTable.parse(f.readAsStringSync());
}

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('c736_geo_');
  });

  tearDown(() {
    if (tmp.existsSync()) {
      tmp.deleteSync(recursive: true);
    }
  });

  group('section 39 item 2: lookup on the fixture', () {
    test('the fixture loads its good rows and no others', () {
      final GeoCountryTable t = _fixture();
      expect(t.rows, _goodRows,
          reason: 'fixture has $_goodRows good rows and three malformed lines '
              'that must be skipped; got rows=${t.rows}. ${_repro('rows')}');
      expect(t.loadError, isNull,
          reason: 'a table with rows has no loadError; got ${t.loadError}');
    });

    for (final MapEntry<String, String?> e in _probes.entries) {
      final String label = e.key.isEmpty ? '<empty string>' : e.key;
      test('lookup("$label") is ${e.value}', () {
        final GeoCountryTable t = _fixture();
        expect(t.lookup(e.key), e.value,
            reason: 'expected lookup("${e.key}") to be ${e.value} but got '
                '${t.lookup(e.key)}. ${_repro(e.key)}');
      });
    }

    test('IPv4 first, middle and last address of a range', () {
      final GeoCountryTable t = _fixture();
      expect(<String?>[
        t.lookup('192.0.2.0'),
        t.lookup('192.0.2.128'),
        t.lookup('192.0.2.255'),
      ], <String?>[
        'AA',
        'AA',
        'AA'
      ], reason: 'first, middle, last of 192.0.2.0-192.0.2.255');
    });

    test('IPv6 first, middle and last address of a range', () {
      final GeoCountryTable t = _fixture();
      expect(<String?>[
        t.lookup('2001:db8::'),
        t.lookup('2001:db8::8000'),
        t.lookup('2001:db8::ffff'),
      ], <String?>[
        'EE',
        'EE',
        'EE'
      ], reason: 'first, middle, last of 2001:db8::-2001:db8::ffff');
    });

    test('one past the end of an IPv4 and of an IPv6 range is null', () {
      final GeoCountryTable t = _fixture();
      expect(t.lookup('192.0.3.0'), isNull,
          reason: 'one past 192.0.2.255 is in the gap');
      expect(t.lookup('2001:db8::1:0'), isNull,
          reason: 'one past 2001:db8::ffff is in the gap');
    });

    test('an address inside a gap between ranges is null', () {
      final GeoCountryTable t = _fixture();
      expect(t.lookup('198.51.99.1'), isNull);
      expect(t.lookup('2001:db8:0:1::'), isNull);
    });

    test('ZZ is null although the address is in a loaded range', () {
      final GeoCountryTable t = _fixture();
      expect(t.lookup('203.0.115.0'), isNull);
      expect(t.lookup('203.0.115.255'), isNull);
    });

    test('a lower-case code answers upper case', () {
      final GeoCountryTable t = _fixture();
      expect(t.lookup('203.0.116.0'), 'DD',
          reason: 'item 2: the row\'s two-letter code, upper case; the row '
              'says "dd"');
    });

    test('a three-letter code is null', () {
      final GeoCountryTable t = _fixture();
      expect(t.lookup('203.0.117.0'), isNull,
          reason: 'item 2: a code that is not two ASCII letters; the row '
              'says "USA"');
    });

    test('the malformed rows are skipped and their neighbours still load', () {
      final GeoCountryTable t = _fixture();
      expect(t.lookup('198.51.100.1'), 'BB', reason: 'row before a bad line');
      expect(t.lookup('203.0.113.1'), 'CC', reason: 'row after a bad line');
      expect(t.lookup('198.51.101.5'), isNull,
          reason: 'the two-column line must not have produced a range');
      expect(t.lookup('203.0.114.5'), isNull,
          reason: 'the line whose start is not an address must not have '
              'produced a range');
    });

    test('`::ffff:` maps to the IPv4 address', () {
      final GeoCountryTable t = _fixture();
      expect(t.lookup('::ffff:192.0.2.10'), t.lookup('192.0.2.10'));
      expect(t.lookup('::ffff:192.0.2.10'), 'AA');
    });

    test('unknown, empty and garbage give null and do not throw', () {
      final GeoCountryTable t = _fixture();
      for (final String s in <String>[
        'unknown',
        '',
        'garbage',
        '999.1.1.1',
        '1.2.3',
        '::ffff:999.1.1.1',
        '2001:db8:::1',
        '2001:db8::g',
        '1.2.3.4:5',
      ]) {
        expect(t.lookup(s), isNull, reason: 'lookup("$s"). ${_repro(s)}');
      }
    });
  });

  group('section 39 item 1: parse', () {
    test('a header-less two-row text loads two rows', () {
      final GeoCountryTable t =
          GeoCountryTable.parse('1.0.0.0,1.0.0.255,AU\n2.0.0.0,2.0.0.255,FR\n');
      expect(t.rows, 2);
      expect(t.lookup('1.0.0.77'), 'AU');
      expect(t.lookup('2.0.0.1'), 'FR');
    });

    test('a missing final newline still loads the last row', () {
      final GeoCountryTable t =
          GeoCountryTable.parse('1.0.0.0,1.0.0.255,AU\n2.0.0.0,2.0.0.255,FR');
      expect(t.rows, 2, reason: 'a missing final newline');
      expect(t.lookup('2.0.0.255'), 'FR');
    });

    test('a wrong column count is skipped, neighbours kept', () {
      final GeoCountryTable t = GeoCountryTable.parse(
          '1.0.0.0,1.0.0.255,AU\n3.0.0.0,3.0.0.255\n4.0.0.0,4.0.0.255,US,x\n'
          '5.0.0.0,5.0.0.255,DE\n');
      expect(t.rows, 2,
          reason: 'two-column and four-column lines are malformed');
      expect(t.lookup('3.0.0.1'), isNull);
      expect(t.lookup('4.0.0.1'), isNull);
      expect(t.lookup('1.0.0.1'), 'AU');
      expect(t.lookup('5.0.0.1'), 'DE');
    });

    test('a bad address on either side is skipped, neighbours kept', () {
      final GeoCountryTable t = GeoCountryTable.parse(
          '1.0.0.0,1.0.0.255,AU\nx,3.0.0.255,US\n4.0.0.0,y,US\n'
          '999.0.0.0,999.0.0.255,US\n5.0.0.0,5.0.0.255,DE\n');
      expect(t.rows, 2);
      expect(t.lookup('4.0.0.1'), isNull);
      expect(t.lookup('5.0.0.1'), 'DE');
    });

    test('garbage text never throws and loads nothing', () {
      final GeoCountryTable t =
          GeoCountryTable.parse('\u0000\u0001 not csv\n,,\n,\n');
      expect(t.rows, 0);
      expect(t.lookup('1.2.3.4'), isNull);
    });

    test('an empty string loads nothing', () {
      final GeoCountryTable t = GeoCountryTable.parse('');
      expect(t.rows, 0);
      expect(t.lookup('1.2.3.4'), isNull);
    });

    test('a range of one address is hit and its neighbours are not', () {
      final GeoCountryTable t = GeoCountryTable.parse('9.9.9.9,9.9.9.9,CH\n');
      expect(t.lookup('9.9.9.9'), 'CH');
      expect(t.lookup('9.9.9.8'), isNull);
      expect(t.lookup('9.9.9.10'), isNull);
    });

    test('the whole IPv4 space and the top IPv6 address are reachable', () {
      final GeoCountryTable t =
          GeoCountryTable.parse('0.0.0.0,255.255.255.255,AA\n'
              'ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff,'
              'ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff,BB\n');
      expect(t.lookup('0.0.0.0'), 'AA');
      expect(t.lookup('255.255.255.255'), 'AA');
      expect(t.lookup('ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff'), 'BB');
      expect(t.lookup('ffff:ffff:ffff:ffff:ffff:ffff:ffff:fffe'), isNull);
    });
  });

  group('section 39 item 1: loading files', () {
    test('an empty table has no rows and every lookup is null', () {
      final GeoCountryTable t = GeoCountryTable.empty();
      expect(t.rows, 0);
      expect(t.lookup('192.0.2.10'), isNull);
      expect(t.lookup('::ffff:192.0.2.10'), isNull);
      expect(t.lookup('unknown'), isNull);
    });

    test('an empty file is an empty table with a loadError', () {
      final File f = File('${tmp.path}/empty.csv')..writeAsStringSync('');
      final GeoCountryTable t = GeoCountryTable.loadFile(f.path);
      expect(t.rows, 0);
      expect(t.loadError, isNotNull,
          reason: 'item 1: a file in which no row parses is no table');
      expect(t.lookup('192.0.2.10'), isNull);
    });

    test('an empty gzip file is an empty table with a loadError', () {
      final File f = File('${tmp.path}/empty.csv.gz')
        ..writeAsBytesSync(gzip.encode(<int>[]));
      final GeoCountryTable t = GeoCountryTable.loadFile(f.path);
      expect(t.rows, 0);
      expect(t.loadError, isNotNull);
      expect(t.lookup('192.0.2.10'), isNull);
    });

    test('a file of only malformed rows is no table', () {
      final File f = File('${tmp.path}/bad.csv')
        ..writeAsStringSync('a,b\nnot,an,ip\n\n');
      final GeoCountryTable t = GeoCountryTable.loadFile(f.path);
      expect(t.rows, 0);
      expect(t.loadError, isNotNull);
    });

    test('a missing file: loadError set, rows 0, lookup null, no throw', () {
      final String path = '${tmp.path}/does-not-exist.csv.gz';
      final GeoCountryTable t = GeoCountryTable.loadFile(path);
      expect(t.loadError, isNotNull,
          reason: 'item 1: a missing file means no table, with a reason');
      expect(t.rows, 0);
      expect(t.lookup('192.0.2.10'), isNull);
    });

    test('loadFile(null) is an empty table with a loadError', () {
      final GeoCountryTable t = GeoCountryTable.loadFile(null);
      expect(t.loadError, isNotNull);
      expect(t.rows, 0);
      expect(t.lookup('192.0.2.10'), isNull);
    });

    test('loadFile(\'\') is an empty table with a loadError', () {
      final GeoCountryTable t = GeoCountryTable.loadFile('');
      expect(t.loadError, isNotNull);
      expect(t.rows, 0);
    });

    test('a directory in place of the file does not throw', () {
      final GeoCountryTable t = GeoCountryTable.loadFile(tmp.path);
      expect(t.loadError, isNotNull);
      expect(t.rows, 0);
    });

    test('a .gz name over bytes that are not gzip does not throw', () {
      final File f = File('${tmp.path}/broken.csv.gz')
        ..writeAsStringSync('this is not gzip data');
      final GeoCountryTable t = GeoCountryTable.loadFile(f.path);
      expect(t.loadError, isNotNull,
          reason: 'item 1: unreadable means no table, never fatal');
      expect(t.rows, 0);
      expect(t.lookup('192.0.2.10'), isNull);
    });

    test('a loaded plain file has no loadError and the fixture rows', () {
      final GeoCountryTable t = GeoCountryTable.loadFile(_fixturePath);
      expect(t.loadError, isNull);
      expect(t.rows, _goodRows);
    });

    test('the .gz and the plain file give identical answers on every probe',
        () {
      final File gz = File('${tmp.path}/country_fixture.csv.gz')
        ..writeAsBytesSync(gzip.encode(File(_fixturePath).readAsBytesSync()));
      final GeoCountryTable plain = GeoCountryTable.loadFile(_fixturePath);
      final GeoCountryTable zipped = GeoCountryTable.loadFile(gz.path);
      expect(zipped.loadError, isNull,
          reason: 'a name ending .gz is gunzipped on load');
      expect(zipped.rows, plain.rows,
          reason: 'same bytes, same row count; plain ${plain.rows}, '
              'gzip ${zipped.rows}');
      final List<String> mismatches = <String>[];
      for (final String probe in _probes.keys) {
        if (plain.lookup(probe) != zipped.lookup(probe)) {
          mismatches.add(
              '"$probe": plain=${plain.lookup(probe)} gz=${zipped.lookup(probe)}');
        }
      }
      expect(mismatches, isEmpty,
          reason: 'plain and gzip must agree on every probe; differing: '
              '$mismatches');
      for (final MapEntry<String, String?> e in _probes.entries) {
        expect(zipped.lookup(e.key), e.value,
            reason: 'gzip table, lookup("${e.key}"). ${_repro(e.key)}');
      }
    });
  });
}
