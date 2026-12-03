import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Added to a 64-bit half so that a signed comparison orders it like an
/// unsigned one.
const int _bias = -9223372036854775808;

/// An offline IP-to-country table, `docs/PROTOCOL.md` section 39 items 1 and
/// 2. Ranges are kept in sorted typed arrays and found by binary search: no
/// per-row object, no allocation per lookup beyond parsing the address.
class GeoCountryTable {
  /// A table with no rows: every lookup is null.
  GeoCountryTable.empty()
      : _v4Start = Uint32List(0),
        _v4End = Uint32List(0),
        _v4Code = Uint8List(0),
        _v6StartHi = Int64List(0),
        _v6StartLo = Int64List(0),
        _v6EndHi = Int64List(0),
        _v6EndLo = Int64List(0),
        _v6Code = Uint8List(0),
        _codes = const <String>[],
        loadError = 'no rows';

  GeoCountryTable._(
    this._v4Start,
    this._v4End,
    this._v4Code,
    this._v6StartHi,
    this._v6StartLo,
    this._v6EndHi,
    this._v6EndLo,
    this._v6Code,
    this._codes,
  ) : loadError = null;

  GeoCountryTable._failed(String reason)
      : _v4Start = Uint32List(0),
        _v4End = Uint32List(0),
        _v4Code = Uint8List(0),
        _v6StartHi = Int64List(0),
        _v6StartLo = Int64List(0),
        _v6EndHi = Int64List(0),
        _v6EndLo = Int64List(0),
        _v6Code = Uint8List(0),
        _codes = const <String>[],
        loadError = reason;

  /// Parses DB-IP country CSV text (`start,end,CC` per line, IPv4 and IPv6
  /// mixed). Malformed rows are skipped. Never throws.
  factory GeoCountryTable.parse(String csv) {
    try {
      return _parseBytes(utf8.encode(csv));
    } on Object {
      return GeoCountryTable._failed('unreadable');
    }
  }

  /// Reads [path] (gunzipped when it ends in `.gz`) and parses it. Null,
  /// empty, missing or unreadable gives an empty table with [loadError] set.
  /// Never throws.
  factory GeoCountryTable.loadFile(String? path) {
    if (path == null || path.isEmpty) {
      return GeoCountryTable._failed('unset');
    }
    try {
      final File file = File(path);
      if (!file.existsSync()) {
        return GeoCountryTable._failed('missing');
      }
      final _Builder builder = _Builder();
      if (path.endsWith('.gz')) {
        final ByteConversionSink sink = gzip.decoder.startChunkedConversion(
          _ChunkSink(builder.feed),
        );
        sink.add(file.readAsBytesSync());
        sink.close();
        return builder.finish();
      }
      final RandomAccessFile reader = file.openSync();
      try {
        while (true) {
          final Uint8List chunk = reader.readSync(1 << 18);
          if (chunk.isEmpty) {
            break;
          }
          builder.feed(chunk);
        }
      } finally {
        reader.closeSync();
      }
      return builder.finish();
    } on Object {
      return GeoCountryTable._failed('unreadable');
    }
  }

  final Uint32List _v4Start;
  final Uint32List _v4End;
  final Uint8List _v4Code;
  final Int64List _v6StartHi;
  final Int64List _v6StartLo;
  final Int64List _v6EndHi;
  final Int64List _v6EndLo;
  final Uint8List _v6Code;

  /// The distinct codes, in order of first appearance; a row stores an index.
  final List<String> _codes;

  /// Rows loaded (IPv4 + IPv6).
  int get rows => _v4Start.length + _v6StartHi.length;

  /// Short reason when nothing was loaded (`unset`, `missing`, `unreadable`,
  /// `no rows`), else null.
  final String? loadError;

  /// Section 39 item 2.
  String? lookup(String ip) {
    final _Ip? parsed = _parseIp(ip.codeUnits, 0, ip.length);
    if (parsed == null) {
      return null;
    }
    final int index;
    if (parsed.v6) {
      index = _find6(parsed.hi + _bias, parsed.lo + _bias);
    } else {
      index = _find4(parsed.lo);
    }
    if (index < 0) {
      return null;
    }
    final String code = _codes[index];
    return code == 'ZZ' ? null : code;
  }

  int _find4(int value) {
    int low = 0;
    int high = _v4Start.length - 1;
    while (low <= high) {
      final int mid = (low + high) >> 1;
      if (value < _v4Start[mid]) {
        high = mid - 1;
      } else if (value > _v4End[mid]) {
        low = mid + 1;
      } else {
        return _v4Code[mid];
      }
    }
    return -1;
  }

  int _find6(int hi, int lo) {
    int low = 0;
    int high = _v6StartHi.length - 1;
    while (low <= high) {
      final int mid = (low + high) >> 1;
      if (_less(hi, lo, _v6StartHi[mid], _v6StartLo[mid])) {
        high = mid - 1;
      } else if (_less(_v6EndHi[mid], _v6EndLo[mid], hi, lo)) {
        low = mid + 1;
      } else {
        return _v6Code[mid];
      }
    }
    return -1;
  }
}

/// Both halves are already biased, so signed comparison is unsigned order.
bool _less(int aHi, int aLo, int bHi, int bLo) =>
    aHi < bHi || (aHi == bHi && aLo < bLo);

class _Ip {
  const _Ip(this.v6, this.hi, this.lo);

  final bool v6;

  /// Upper 64 bits for IPv6, zero for IPv4.
  final int hi;

  /// Lower 64 bits for IPv6, the 32-bit address for IPv4.
  final int lo;
}

/// Parses a dotted IPv4 or a colon IPv6 address. An IPv4-mapped IPv6 address
/// comes back as the IPv4 address. Null when it is neither.
_Ip? _parseIp(List<int> text, int from, int to, {bool mapped = true}) {
  if (to <= from || to - from > 45) {
    return null;
  }
  bool colon = false;
  for (int i = from; i < to; i++) {
    if (text[i] == 0x3A) {
      colon = true;
      break;
    }
  }
  if (colon) {
    final _Ip? v6 = _parseV6(text, from, to);
    if (mapped && v6 != null && v6.hi == 0 && (v6.lo >> 32) == 0xFFFF) {
      return _Ip(false, 0, v6.lo & 0xFFFFFFFF);
    }
    return v6;
  }
  final int? v4 = _parseV4(text, from, to);
  return v4 == null ? null : _Ip(false, 0, v4);
}

int? _parseV4(List<int> text, int from, int to) {
  int result = 0;
  int parts = 0;
  int value = 0;
  int digits = 0;
  for (int i = from; i <= to; i++) {
    final int c = i == to ? 0x2E : text[i];
    if (c >= 0x30 && c <= 0x39) {
      value = value * 10 + (c - 0x30);
      digits++;
      if (digits > 3 || value > 255) {
        return null;
      }
    } else if (c == 0x2E) {
      if (digits == 0) {
        return null;
      }
      result = (result << 8) | value;
      parts++;
      value = 0;
      digits = 0;
    } else {
      return null;
    }
  }
  return parts == 4 ? result : null;
}

int _hexValue(int c) {
  if (c >= 0x30 && c <= 0x39) {
    return c - 0x30;
  }
  if (c >= 0x61 && c <= 0x66) {
    return c - 0x61 + 10;
  }
  if (c >= 0x41 && c <= 0x46) {
    return c - 0x41 + 10;
  }
  return -1;
}

_Ip? _parseV6(List<int> text, int from, int to) {
  // Groups before and after a `::`, each a 16-bit value.
  final List<int> head = <int>[];
  final List<int> tail = <int>[];
  List<int> into = head;
  bool compressed = false;
  int i = from;
  final int n = to;
  if (n - from >= 2 && text[from] == 0x3A && text[from + 1] == 0x3A) {
    compressed = true;
    into = tail;
    i = from + 2;
  } else if (text[from] == 0x3A) {
    return null;
  }
  while (i < n) {
    final int start = i;
    int value = 0;
    while (i < n && _hexValue(text[i]) >= 0) {
      value = (value << 4) | _hexValue(text[i]);
      i++;
    }
    final int len = i - start;
    if (i < n && text[i] == 0x2E) {
      // An embedded IPv4 tail, which must end the address.
      final int? v4 = _parseV4(text, start, n);
      if (v4 == null) {
        return null;
      }
      into
        ..add(v4 >> 16)
        ..add(v4 & 0xFFFF);
      i = n;
      break;
    }
    if (len == 0 || len > 4) {
      return null;
    }
    into.add(value);
    if (i == n) {
      break;
    }
    if (text[i] != 0x3A) {
      return null;
    }
    i++;
    if (i < n && text[i] == 0x3A) {
      if (compressed) {
        return null;
      }
      compressed = true;
      into = tail;
      i++;
    } else if (i == n) {
      return null;
    }
  }
  final int total = head.length + tail.length;
  if (compressed ? total > 7 : total != 8) {
    return null;
  }
  final List<int> groups = <int>[
    ...head,
    for (int k = 0; k < 8 - total; k++) 0,
    ...tail,
  ];
  int hi = 0;
  int lo = 0;
  for (int k = 0; k < 4; k++) {
    hi = (hi << 16) | groups[k];
    lo = (lo << 16) | groups[k + 4];
  }
  return _Ip(true, hi, lo);
}

/// A row's code is two ASCII letters in either case, stored upper case.
bool _isLetter(int c) => (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);

/// Upper case form of an ASCII letter.
int _upper(int c) => c >= 0x61 ? c - 0x20 : c;

class _ChunkSink extends ByteConversionSinkBase {
  _ChunkSink(this._onChunk);

  final void Function(List<int>) _onChunk;

  @override
  void add(List<int> chunk) => _onChunk(chunk);

  @override
  void close() {}
}

/// Collects rows line by line, so a gunzipped file never has to exist whole.
class _Builder {
  final List<String> codes = <String>[];
  final Map<int, int> codeIndex = <int, int>{};
  final _Buf v4Start = _Buf();
  final _Buf v4End = _Buf();
  final _Buf v4Code = _Buf();
  final _Buf v6StartHi = _Buf();
  final _Buf v6StartLo = _Buf();
  final _Buf v6EndHi = _Buf();
  final _Buf v6EndLo = _Buf();
  final _Buf v6Code = _Buf();

  /// The unfinished last line of the previous chunk.
  final BytesBuilder _carry = BytesBuilder(copy: false);

  void feed(List<int> chunk) {
    int lineStart = 0;
    final int n = chunk.length;
    while (lineStart < n) {
      int lineEnd = lineStart;
      while (lineEnd < n && chunk[lineEnd] != 0x0A) {
        lineEnd++;
      }
      if (lineEnd == n) {
        _carry.add(Uint8List.fromList(chunk.sublist(lineStart)));
        return;
      }
      if (_carry.isNotEmpty) {
        _carry.add(Uint8List.fromList(chunk.sublist(lineStart, lineEnd)));
        final Uint8List line = _carry.takeBytes();
        addLine(line, 0, line.length);
      } else {
        addLine(chunk, lineStart, lineEnd);
      }
      lineStart = lineEnd + 1;
    }
  }

  void addLine(List<int> bytes, int begin, int stop) {
    int lineEnd = stop;
    if (lineEnd > begin && bytes[lineEnd - 1] == 0x0D) {
      lineEnd--;
    }
    int first = -1;
    int second = -1;
    for (int k = begin; k < lineEnd; k++) {
      if (bytes[k] == 0x2C) {
        if (first < 0) {
          first = k;
        } else if (second < 0) {
          second = k;
        } else {
          second = -2;
          break;
        }
      }
    }
    if (first < 0 || second < 0) {
      return;
    }
    int codeFrom = second + 1;
    int codeTo = lineEnd;
    if (codeTo - codeFrom == 4 &&
        bytes[codeFrom] == 0x22 &&
        bytes[codeTo - 1] == 0x22) {
      codeFrom++;
      codeTo--;
    }
    if (codeTo - codeFrom != 2 ||
        !_isLetter(bytes[codeFrom]) ||
        !_isLetter(bytes[codeFrom + 1])) {
      return;
    }
    final _Ip? start = _parseIp(bytes, begin, first, mapped: false);
    final _Ip? end = _parseIp(bytes, first + 1, second, mapped: false);
    if (start == null || end == null || start.v6 != end.v6) {
      return;
    }
    final int c1 = _upper(bytes[codeFrom]);
    final int c2 = _upper(bytes[codeFrom + 1]);
    final int key = (c1 << 8) | c2;
    int index = codeIndex[key] ?? -1;
    if (index < 0) {
      if (codes.length >= 255) {
        return;
      }
      index = codes.length;
      codeIndex[key] = index;
      codes.add(String.fromCharCodes(<int>[c1, c2]));
    }
    if (start.v6) {
      final int sHi = start.hi + _bias;
      final int sLo = start.lo + _bias;
      final int eHi = end.hi + _bias;
      final int eLo = end.lo + _bias;
      if (_less(eHi, eLo, sHi, sLo)) {
        return;
      }
      v6StartHi.add(sHi);
      v6StartLo.add(sLo);
      v6EndHi.add(eHi);
      v6EndLo.add(eLo);
      v6Code.add(index);
    } else {
      if (end.lo < start.lo) {
        return;
      }
      v4Start.add(start.lo);
      v4End.add(end.lo);
      v4Code.add(index);
    }
  }

  GeoCountryTable finish() {
    if (_carry.isNotEmpty) {
      final Uint8List line = _carry.takeBytes();
      addLine(line, 0, line.length);
    }
    if (v4Start.length == 0 && v6StartHi.length == 0) {
      return GeoCountryTable._failed('no rows');
    }
    final Int64List? order4 = _sortedOrder(v4Start.length, (int a, int b) {
      return v4Start[a].compareTo(v4Start[b]);
    });
    final Int64List? order6 = _sortedOrder(v6StartHi.length, (int a, int b) {
      if (v6StartHi[a] != v6StartHi[b]) {
        return v6StartHi[a].compareTo(v6StartHi[b]);
      }
      return v6StartLo[a].compareTo(v6StartLo[b]);
    });
    return GeoCountryTable._(
      _u32(v4Start, order4),
      _u32(v4End, order4),
      _u8(v4Code, order4),
      _i64(v6StartHi, order6),
      _i64(v6StartLo, order6),
      _i64(v6EndHi, order6),
      _i64(v6EndLo, order6),
      _u8(v6Code, order6),
      List<String>.unmodifiable(codes),
    );
  }
}

GeoCountryTable _parseBytes(List<int> bytes) {
  final _Builder builder = _Builder()..feed(bytes);
  return builder.finish();
}

/// A growing column of 64-bit values.
class _Buf {
  Int64List _data = Int64List(1024);
  int length = 0;

  void add(int value) {
    if (length == _data.length) {
      final Int64List grown = Int64List(length * 2);
      grown.setRange(0, length, _data);
      _data = grown;
    }
    _data[length++] = value;
  }

  int operator [](int i) => _data[i];
}

Uint32List _u32(_Buf b, Int64List? order) {
  final Uint32List out = Uint32List(b.length);
  for (int i = 0; i < out.length; i++) {
    out[i] = b[order == null ? i : order[i]];
  }
  return out;
}

Uint8List _u8(_Buf b, Int64List? order) {
  final Uint8List out = Uint8List(b.length);
  for (int i = 0; i < out.length; i++) {
    out[i] = b[order == null ? i : order[i]];
  }
  return out;
}

Int64List _i64(_Buf b, Int64List? order) {
  final Int64List out = Int64List(b.length);
  for (int i = 0; i < out.length; i++) {
    out[i] = b[order == null ? i : order[i]];
  }
  return out;
}

/// The row order that sorts [count] rows by start, or null when the rows
/// already are in that order (the published file is).
Int64List? _sortedOrder(int count, int Function(int, int) compare) {
  bool sorted = true;
  for (int i = 1; i < count; i++) {
    if (compare(i - 1, i) > 0) {
      sorted = false;
      break;
    }
  }
  if (sorted) {
    return null;
  }
  final List<int> order = List<int>.generate(count, (int i) => i)
    ..sort(compare);
  return Int64List.fromList(order);
}
