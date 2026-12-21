// docs/PROTOCOL.md section 51.2: the strict check a profile photo passes
// before it is stored. The server never decodes the picture: it reads only
// the RIFF container and the few header bytes that carry the size, and
// refuses everything it does not expect. Nothing here allocates more than
// the bytes it was handed, and every read is bounds-checked first.

import 'dart:typed_data';

/// Section 51.2: the largest photo accepted, in bytes.
const int maxPhotoBytes = 64 * 1024;

/// Section 51.2: the smallest and largest side, in pixels.
const int minPhotoSide = 64;
const int maxPhotoSide = 512;

/// Why a photo was refused, or [ok].
enum WebpVerdict {
  ok,
  tooLarge,
  notWebp,
  badChunk,
  animated,
  metadata,
  badImage,
  badSize,
}

/// The outcome of [checkWebp]: the verdict, and the picture's size when it
/// was read.
class WebpCheck {
  const WebpCheck(this.verdict, {this.width = 0, this.height = 0});

  final WebpVerdict verdict;
  final int width;
  final int height;

  bool get ok => verdict == WebpVerdict.ok;
}

int _u16(Uint8List b, int at) => b[at] | (b[at + 1] << 8);

int _u24(Uint8List b, int at) => b[at] | (b[at + 1] << 8) | (b[at + 2] << 16);

int _u32(Uint8List b, int at) =>
    b[at] | (b[at + 1] << 8) | (b[at + 2] << 16) | (b[at + 3] << 24);

bool _tag(Uint8List b, int at, String tag) {
  for (int i = 0; i < 4; i++) {
    if (b[at + i] != tag.codeUnitAt(i)) {
      return false;
    }
  }
  return true;
}

String _fourcc(Uint8List b, int at) => String.fromCharCodes(b, at, at + 4);

/// One chunk of the RIFF body: its four letters and where its data lies.
class _Chunk {
  const _Chunk(this.tag, this.start, this.length);

  final String tag;
  final int start;
  final int length;
}

/// VP8X flag bits (WebP container specification).
const int _flagIcc = 0x20;
const int _flagAlpha = 0x10;
const int _flagExif = 0x08;
const int _flagXmp = 0x04;
const int _flagAnimation = 0x02;
const int _flagReserved = 0xC1;

/// Section 51.2: accepts only a still WebP of one VP8 or VP8L image, with an
/// optional VP8X header and an optional ALPH chunk before a VP8 image, no
/// metadata chunk (EXIF, XMP, ICCP) and no animation; the RIFF size must
/// match the byte count exactly; the picture must be [minPhotoSide] to
/// [maxPhotoSide] pixels on each side and its longer side at most 5/4 of its
/// shorter side.
WebpCheck checkWebp(List<int> input) {
  if (input.length > maxPhotoBytes) {
    return const WebpCheck(WebpVerdict.tooLarge);
  }
  final Uint8List b = input is Uint8List ? input : Uint8List.fromList(input);
  if (b.length < 20 ||
      !_tag(b, 0, 'RIFF') ||
      !_tag(b, 8, 'WEBP') ||
      _u32(b, 4) != b.length - 8) {
    return const WebpCheck(WebpVerdict.notWebp);
  }
  final List<_Chunk> chunks = <_Chunk>[];
  int at = 12;
  while (at < b.length) {
    if (at + 8 > b.length) {
      return const WebpCheck(WebpVerdict.badChunk);
    }
    final String tag = _fourcc(b, at);
    final int length = _u32(b, at + 4);
    final int start = at + 8;
    if (length > b.length - start) {
      return const WebpCheck(WebpVerdict.badChunk);
    }
    chunks.add(_Chunk(tag, start, length));
    at = start + length + (length.isOdd ? 1 : 0);
    if (at > b.length) {
      return const WebpCheck(WebpVerdict.badChunk);
    }
  }
  if (chunks.isEmpty) {
    return const WebpCheck(WebpVerdict.badChunk);
  }
  for (final _Chunk c in chunks) {
    switch (c.tag) {
      case 'ANIM':
      case 'ANMF':
        return const WebpCheck(WebpVerdict.animated);
      case 'EXIF':
      case 'XMP ':
      case 'ICCP':
        return const WebpCheck(WebpVerdict.metadata);
      case 'VP8 ':
      case 'VP8L':
      case 'VP8X':
      case 'ALPH':
        break;
      default:
        return const WebpCheck(WebpVerdict.badChunk);
    }
  }
  final _Chunk first = chunks.first;
  int? canvasWidth;
  int? canvasHeight;
  _Chunk image;
  if (first.tag == 'VP8X') {
    if (first.length != 10) {
      return const WebpCheck(WebpVerdict.badChunk);
    }
    final int flags = b[first.start];
    if (flags & _flagAnimation != 0) {
      return const WebpCheck(WebpVerdict.animated);
    }
    if (flags & (_flagIcc | _flagExif | _flagXmp) != 0) {
      return const WebpCheck(WebpVerdict.metadata);
    }
    if (flags & _flagReserved != 0 ||
        b[first.start + 1] != 0 ||
        b[first.start + 2] != 0 ||
        b[first.start + 3] != 0) {
      return const WebpCheck(WebpVerdict.badChunk);
    }
    canvasWidth = _u24(b, first.start + 4) + 1;
    canvasHeight = _u24(b, first.start + 7) + 1;
    final List<_Chunk> rest = chunks.sublist(1);
    final bool alphaFlag = flags & _flagAlpha != 0;
    if (rest.length == 1 && (rest[0].tag == 'VP8 ' || rest[0].tag == 'VP8L')) {
      image = rest[0];
    } else if (rest.length == 2 &&
        rest[0].tag == 'ALPH' &&
        rest[1].tag == 'VP8 ' &&
        alphaFlag) {
      image = rest[1];
    } else {
      return const WebpCheck(WebpVerdict.badChunk);
    }
  } else if (chunks.length == 1 &&
      (first.tag == 'VP8 ' || first.tag == 'VP8L')) {
    image = first;
  } else {
    return const WebpCheck(WebpVerdict.badChunk);
  }
  final (int, int)? size =
      image.tag == 'VP8 ' ? _vp8Size(b, image) : _vp8lSize(b, image);
  if (size == null) {
    return const WebpCheck(WebpVerdict.badImage);
  }
  final (int width, int height) = size;
  if (canvasWidth != null && (canvasWidth != width || canvasHeight != height)) {
    return const WebpCheck(WebpVerdict.badImage);
  }
  final int longer = width > height ? width : height;
  final int shorter = width > height ? height : width;
  if (shorter < minPhotoSide ||
      longer > maxPhotoSide ||
      longer * 4 > shorter * 5) {
    return WebpCheck(WebpVerdict.badSize, width: width, height: height);
  }
  return WebpCheck(WebpVerdict.ok, width: width, height: height);
}

/// A VP8 key frame: a 3 byte frame tag whose low bit is 0, the start code
/// `9d 01 2a`, then 14 bit width and height. The first partition must fit in
/// the chunk.
(int, int)? _vp8Size(Uint8List b, _Chunk c) {
  if (c.length < 10) {
    return null;
  }
  final int s = c.start;
  final int frameTag = _u24(b, s);
  if (frameTag & 1 != 0) {
    return null;
  }
  if ((frameTag >> 1) & 7 > 3) {
    return null;
  }
  if ((frameTag >> 4) & 1 != 1) {
    return null;
  }
  final int partition = frameTag >> 5;
  if (partition > c.length - 10) {
    return null;
  }
  if (b[s + 3] != 0x9d || b[s + 4] != 0x01 || b[s + 5] != 0x2a) {
    return null;
  }
  final int width = _u16(b, s + 6) & 0x3fff;
  final int height = _u16(b, s + 8) & 0x3fff;
  if (width == 0 || height == 0) {
    return null;
  }
  return (width, height);
}

/// A VP8L image: the signature byte `0x2f`, then 14 bits of width minus one,
/// 14 bits of height minus one, one alpha bit and a 3 bit version that must
/// be 0.
(int, int)? _vp8lSize(Uint8List b, _Chunk c) {
  if (c.length < 5) {
    return null;
  }
  final int s = c.start;
  if (b[s] != 0x2f) {
    return null;
  }
  final int bits = _u32(b, s + 1);
  if ((bits >> 29) & 7 != 0) {
    return null;
  }
  final int width = (bits & 0x3fff) + 1;
  final int height = ((bits >> 14) & 0x3fff) + 1;
  return (width, height);
}
