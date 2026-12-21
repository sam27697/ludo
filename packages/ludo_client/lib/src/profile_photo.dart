// The profile photo (docs/PROTOCOL.md section 51): picking a picture,
// making it the small square WebP the server takes, sending it for a
// signed-in player, and keeping it on the device for everyone.
//
// The pipeline is: any picture the phone gives (the picker asks the
// platform for at most 1024 px, which also turns HEIC into JPEG), a centre
// square cut and scaled to 256 x 256 by the engine's own decoder, a PNG of
// that, then the platform WebP encoder at quality 75, lower in steps while
// the result is over 64 KB. The encoder's container is then rebuilt here
// with only the image chunks, so no EXIF, XMP or ICC profile can ride along
// whatever the encoder wrote, and the result is checked against the rules
// of section 51.2 before it is kept or sent.
//
// A guest's photo stays in the app's documents folder and is never sent.
// A signed-in player's photo is sent with PUT /account/photo (51.1 item 3)
// and a copy is kept on the device for home's name chip.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show FilterQuality;
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import 'account.dart';
import 'theme.dart' show LudoColors;

/// Section 51.2: the largest photo the server takes, in bytes.
const int kPhotoMaxBytes = 65536;

/// Section 51.2: the smallest and largest side the server takes.
const int kPhotoMinSide = 64;
const int kPhotoMaxSide = 512;

/// The side of the square this app sends.
const int kPhotoSide = 256;

/// WebP qualities tried in order until the photo fits [kPhotoMaxBytes].
const List<int> kPhotoQualities = <int>[75, 65, 55, 45, 35];

/// The longest side the picker is asked for: enough for a clean 256 px
/// square from any crop, small enough to decode without strain.
const double kPhotoPickSide = 1024;

/// The file a photo is kept in on the device.
const String kDevicePhotoFile = 'profile_photo.webp';

// ---------------------------------------------------------------------------
// Section 51.2, read the same way the server reads it.
// ---------------------------------------------------------------------------

/// Why bytes are not a photo the server takes, or [ok].
enum PhotoVerdict {
  ok,
  tooLarge,
  notWebp,
  badChunk,
  animated,
  metadata,
  badImage,
  badSize,
}

/// The verdict of [checkPhotoWebp] and the picture's size when it was read.
@immutable
class PhotoCheck {
  const PhotoCheck(this.verdict, {this.width = 0, this.height = 0});

  final PhotoVerdict verdict;
  final int width;
  final int height;

  bool get ok => verdict == PhotoVerdict.ok;
}

/// One RIFF chunk: its four letters and where its data lies.
class _RiffChunk {
  const _RiffChunk(this.tag, this.start, this.length);

  final String tag;
  final int start;
  final int length;
}

int _le16(List<int> b, int at) => b[at] | (b[at + 1] << 8);

int _le24(List<int> b, int at) => b[at] | (b[at + 1] << 8) | (b[at + 2] << 16);

int _le32(List<int> b, int at) =>
    b[at] | (b[at + 1] << 8) | (b[at + 2] << 16) | (b[at + 3] << 24);

bool _ascii(List<int> b, int at, String text) {
  for (int i = 0; i < text.length; i++) {
    if (b[at + i] != text.codeUnitAt(i)) {
      return false;
    }
  }
  return true;
}

/// The chunks of a `RIFF....WEBP` file, or null when the header is wrong or
/// the chunks do not end exactly at the end (every odd length padded).
List<_RiffChunk>? _riffChunks(List<int> b) {
  if (b.length < 12 ||
      !_ascii(b, 0, 'RIFF') ||
      !_ascii(b, 8, 'WEBP') ||
      _le32(b, 4) != b.length - 8) {
    return null;
  }
  final List<_RiffChunk> chunks = <_RiffChunk>[];
  int at = 12;
  while (at < b.length) {
    if (at + 8 > b.length) {
      return null;
    }
    final String tag = String.fromCharCodes(b, at, at + 4);
    final int length = _le32(b, at + 4);
    final int start = at + 8;
    final int end = start + length + (length.isOdd ? 1 : 0);
    if (length < 0 || end > b.length) {
      return null;
    }
    chunks.add(_RiffChunk(tag, start, length));
    at = end;
  }
  return chunks;
}

const Set<String> _metadataTags = <String>{'EXIF', 'XMP ', 'ICCP'};
const Set<String> _animationTags = <String>{'ANIM', 'ANMF'};

/// Section 51.2 on [input]: the container, the allowed chunk layouts, no
/// animation or metadata, a sound VP8 or VP8L header, and the size rules.
/// Never decodes the picture.
PhotoCheck checkPhotoWebp(List<int> input) {
  if (input.length > kPhotoMaxBytes) {
    return const PhotoCheck(PhotoVerdict.tooLarge);
  }
  if (input.length < 12 ||
      !_ascii(input, 0, 'RIFF') ||
      !_ascii(input, 8, 'WEBP') ||
      _le32(input, 4) != input.length - 8) {
    return const PhotoCheck(PhotoVerdict.notWebp);
  }
  final List<_RiffChunk>? chunks = _riffChunks(input);
  if (chunks == null) {
    return const PhotoCheck(PhotoVerdict.badChunk);
  }
  final List<String> tags = <String>[for (final _RiffChunk c in chunks) c.tag];
  if (tags.any(_animationTags.contains)) {
    return const PhotoCheck(PhotoVerdict.animated);
  }
  if (tags.any(_metadataTags.contains)) {
    return const PhotoCheck(PhotoVerdict.metadata);
  }
  final String layout = tags.join('|');
  const Set<String> layouts = <String>{
    'VP8 ',
    'VP8L',
    'VP8X|VP8 ',
    'VP8X|VP8L',
    'VP8X|ALPH|VP8 ',
  };
  if (!layouts.contains(layout)) {
    return const PhotoCheck(PhotoVerdict.badChunk);
  }
  int? canvasWidth;
  int? canvasHeight;
  if (tags.first == 'VP8X') {
    final _RiffChunk x = chunks.first;
    if (x.length != 10) {
      return const PhotoCheck(PhotoVerdict.badChunk);
    }
    final int flags = input[x.start];
    if (flags & 0x02 != 0) {
      return const PhotoCheck(PhotoVerdict.animated);
    }
    if (flags & (0x20 | 0x08 | 0x04) != 0) {
      return const PhotoCheck(PhotoVerdict.metadata);
    }
    if (flags & (0xC0 | 0x01) != 0 ||
        input[x.start + 1] != 0 ||
        input[x.start + 2] != 0 ||
        input[x.start + 3] != 0) {
      return const PhotoCheck(PhotoVerdict.badChunk);
    }
    if (tags.contains('ALPH') && flags & 0x10 == 0) {
      return const PhotoCheck(PhotoVerdict.badChunk);
    }
    canvasWidth = _le24(input, x.start + 4) + 1;
    canvasHeight = _le24(input, x.start + 7) + 1;
  }
  final _RiffChunk image = chunks.last;
  final ({int width, int height})? size = image.tag == 'VP8 '
      ? _vp8Size(input, image)
      : _vp8lSize(input, image);
  if (size == null) {
    return const PhotoCheck(PhotoVerdict.badImage);
  }
  if (canvasWidth != null &&
      (canvasWidth != size.width || canvasHeight != size.height)) {
    return const PhotoCheck(PhotoVerdict.badImage);
  }
  final int long = math.max(size.width, size.height);
  final int short = math.min(size.width, size.height);
  if (short < kPhotoMinSide || long > kPhotoMaxSide || long * 4 > short * 5) {
    return PhotoCheck(
      PhotoVerdict.badSize,
      width: size.width,
      height: size.height,
    );
  }
  return PhotoCheck(PhotoVerdict.ok, width: size.width, height: size.height);
}

/// A lossy key frame's size, or null when its header is not sound.
({int width, int height})? _vp8Size(List<int> b, _RiffChunk c) {
  if (c.length < 10) {
    return null;
  }
  final int tag = _le24(b, c.start);
  final bool keyFrame = tag & 0x01 == 0;
  final int version = (tag >> 1) & 0x07;
  final bool shown = (tag >> 4) & 0x01 == 1;
  final int firstPartition = tag >> 5;
  if (!keyFrame || version > 3 || !shown || firstPartition > c.length - 10) {
    return null;
  }
  if (b[c.start + 3] != 0x9d ||
      b[c.start + 4] != 0x01 ||
      b[c.start + 5] != 0x2a) {
    return null;
  }
  final int width = _le16(b, c.start + 6) & 0x3fff;
  final int height = _le16(b, c.start + 8) & 0x3fff;
  if (width == 0 || height == 0) {
    return null;
  }
  return (width: width, height: height);
}

/// A lossless image's size, or null when its header is not sound.
({int width, int height})? _vp8lSize(List<int> b, _RiffChunk c) {
  if (c.length < 5 || b[c.start] != 0x2f) {
    return null;
  }
  final int bits = _le32(b, c.start + 1);
  final int version = (bits >> 29) & 0x07;
  if (version != 0) {
    return null;
  }
  return (width: (bits & 0x3fff) + 1, height: ((bits >> 14) & 0x3fff) + 1);
}

/// [webp] rebuilt with only its picture: one `VP8 ` or `VP8L` chunk, or
/// `VP8X` (alpha flag only) + `ALPH` + `VP8 ` when the picture has an alpha
/// plane. Every other chunk, EXIF, XMP and ICC included, is dropped. Null
/// when there is no single still picture to keep.
Uint8List? cleanPhotoWebp(Uint8List webp) {
  final List<_RiffChunk>? chunks = _riffChunks(webp);
  if (chunks == null) {
    return null;
  }
  if (chunks.any((_RiffChunk c) => _animationTags.contains(c.tag))) {
    return null;
  }
  final List<_RiffChunk> images = <_RiffChunk>[
    for (final _RiffChunk c in chunks)
      if (c.tag == 'VP8 ' || c.tag == 'VP8L') c,
  ];
  if (images.length != 1) {
    return null;
  }
  final _RiffChunk image = images.single;
  final List<_RiffChunk> alpha = <_RiffChunk>[
    for (final _RiffChunk c in chunks)
      if (c.tag == 'ALPH') c,
  ];
  final List<_RiffChunk> keep;
  Uint8List? header;
  if (image.tag == 'VP8 ' && alpha.length == 1) {
    final ({int width, int height})? size = _vp8Size(webp, image);
    if (size == null) {
      return null;
    }
    header = Uint8List(10);
    header[0] = 0x10;
    _put24(header, 4, size.width - 1);
    _put24(header, 7, size.height - 1);
    keep = <_RiffChunk>[alpha.single, image];
  } else {
    keep = <_RiffChunk>[image];
  }
  final BytesBuilder out = BytesBuilder(copy: false);
  void chunk(String tag, List<int> data) {
    out.add(tag.codeUnits);
    final Uint8List length = Uint8List(4);
    _put32(length, 0, data.length);
    out.add(length);
    out.add(data);
    if (data.length.isOdd) {
      out.addByte(0);
    }
  }

  if (header != null) {
    chunk('VP8X', header);
  }
  for (final _RiffChunk c in keep) {
    chunk(c.tag, Uint8List.sublistView(webp, c.start, c.start + c.length));
  }
  final Uint8List body = out.takeBytes();
  final Uint8List file = Uint8List(12 + body.length);
  file.setAll(0, 'RIFF'.codeUnits);
  _put32(file, 4, body.length + 4);
  file.setAll(8, 'WEBP'.codeUnits);
  file.setAll(12, body);
  return file;
}

void _put24(Uint8List b, int at, int v) {
  b[at] = v & 0xff;
  b[at + 1] = (v >> 8) & 0xff;
  b[at + 2] = (v >> 16) & 0xff;
}

void _put32(Uint8List b, int at, int v) {
  _put24(b, at, v);
  b[at + 3] = (v >> 24) & 0xff;
}

// ---------------------------------------------------------------------------
// Making the photo.
// ---------------------------------------------------------------------------

/// Turns a PNG of [side] x [side] into WebP at [quality]; null on failure.
typedef WebpEncoder = Future<Uint8List?> Function(
  Uint8List png, {
  required int quality,
});

/// The platform encoder: Android's own WebP writer, given a PNG already at
/// its final size so it never scales, and told to keep no EXIF.
Future<Uint8List?> platformWebpEncoder(Uint8List png, {required int quality}) {
  return FlutterImageCompress.compressWithList(
    png,
    minWidth: kPhotoSide,
    minHeight: kPhotoSide,
    quality: quality,
    format: CompressFormat.webp,
    keepExif: false,
  );
}

/// Set by tests to stand in for [platformWebpEncoder].
WebpEncoder? debugWebpEncoderOverride;

/// How making a photo ended.
enum PhotoPrepareProblem {
  /// The engine could not decode the picture.
  unreadable,

  /// The encoder failed or gave bytes that are not a still WebP.
  encodeFailed,

  /// Even the lowest quality is over [kPhotoMaxBytes].
  tooLarge,
}

/// The WebP bytes, or why there are none.
@immutable
class PreparedPhoto {
  const PreparedPhoto.ok(Uint8List this.bytes, {required this.quality})
    : problem = null;

  const PreparedPhoto.problem(PhotoPrepareProblem this.problem)
    : bytes = null,
      quality = 0;

  final Uint8List? bytes;
  final int quality;
  final PhotoPrepareProblem? problem;

  bool get ok => bytes != null;
}

/// A [side] x [side] PNG of the centre square of [source], scaled with a
/// smooth filter on an opaque ground. Null when [source] cannot be decoded.
Future<Uint8List?> squarePng(Uint8List source, {int side = kPhotoSide}) async {
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? decoded;
  ui.Image? square;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(source);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final int width = descriptor.width;
    final int height = descriptor.height;
    if (width <= 0 || height <= 0) {
      return null;
    }
    // Decode no larger than needed: the short side at [side] or a little
    // over, never upscaled by the decoder.
    final double scale = math.min(1, side / math.min(width, height));
    codec = await descriptor.instantiateCodec(
      targetWidth: math.max(1, (width * scale).ceil()),
      targetHeight: math.max(1, (height * scale).ceil()),
    );
    decoded = (await codec.getNextFrame()).image;
    final double cut = math.min(decoded.width, decoded.height).toDouble();
    final ui.Rect from = ui.Rect.fromLTWH(
      (decoded.width - cut) / 2,
      (decoded.height - cut) / 2,
      cut,
      cut,
    );
    final ui.Rect to = ui.Rect.fromLTWH(0, 0, side.toDouble(), side.toDouble());
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    final ui.Canvas canvas = ui.Canvas(recorder, to);
    // An opaque ground first, so a transparent PNG never needs an alpha
    // plane in the WebP.
    canvas.drawRect(to, ui.Paint()..color = LudoColors.paperElevated);
    canvas.drawImageRect(
      decoded,
      from,
      to,
      ui.Paint()..filterQuality = FilterQuality.high,
    );
    final ui.Picture picture = recorder.endRecording();
    square = await picture.toImage(side, side);
    picture.dispose();
    final ByteData? png = await square.toByteData(
      format: ui.ImageByteFormat.png,
    );
    return png?.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
  } on Object {
    return null;
  } finally {
    square?.dispose();
    decoded?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}

/// [source] (any picture the engine decodes) made into the photo the
/// server takes: 256 x 256, WebP, metadata dropped, under 64 KB, and
/// passing [checkPhotoWebp].
Future<PreparedPhoto> preparePhoto(
  Uint8List source, {
  WebpEncoder? encoder,
}) async {
  final Uint8List? png = await squarePng(source);
  if (png == null) {
    return const PreparedPhoto.problem(PhotoPrepareProblem.unreadable);
  }
  final WebpEncoder encode =
      encoder ?? debugWebpEncoderOverride ?? platformWebpEncoder;
  for (final int quality in kPhotoQualities) {
    Uint8List? raw;
    try {
      raw = await encode(png, quality: quality);
    } on Object catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'profile photo',
          context: ErrorDescription('encoding the photo as WebP'),
        ),
      );
      raw = null;
    }
    final Uint8List? clean = raw == null ? null : cleanPhotoWebp(raw);
    if (clean == null) {
      return const PreparedPhoto.problem(PhotoPrepareProblem.encodeFailed);
    }
    final PhotoCheck check = checkPhotoWebp(clean);
    if (check.verdict == PhotoVerdict.tooLarge) {
      continue;
    }
    if (!check.ok) {
      return const PreparedPhoto.problem(PhotoPrepareProblem.encodeFailed);
    }
    return PreparedPhoto.ok(clean, quality: quality);
  }
  return const PreparedPhoto.problem(PhotoPrepareProblem.tooLarge);
}

// ---------------------------------------------------------------------------
// Picking.
// ---------------------------------------------------------------------------

/// Where a picture comes from.
enum PhotoSource { gallery, camera }

/// Gives the bytes of a picture the player picked, or null when they backed
/// out.
typedef PhotoPicker = Future<Uint8List?> Function(PhotoSource source);

/// The real picker: the system photo picker for the gallery (no storage
/// permission) and the camera app for a new photo (no camera permission of
/// this app's own), each asked for at most [kPhotoPickSide] px.
Future<Uint8List?> platformPhotoPicker(PhotoSource source) async {
  final XFile? file = await ImagePicker().pickImage(
    source: source == PhotoSource.camera
        ? ImageSource.camera
        : ImageSource.gallery,
    maxWidth: kPhotoPickSide,
    maxHeight: kPhotoPickSide,
    imageQuality: 95,
    requestFullMetadata: false,
  );
  return file?.readAsBytes();
}

/// Set by tests to stand in for [platformPhotoPicker].
PhotoPicker? debugPhotoPickerOverride;

/// The picker the app uses.
PhotoPicker get photoPicker => debugPhotoPickerOverride ?? platformPhotoPicker;

// ---------------------------------------------------------------------------
// The photo kept on this device.
// ---------------------------------------------------------------------------

/// The photo kept in the app's documents folder: a guest's only copy, and a
/// signed-in player's copy for home's name chip. Never sent anywhere by
/// this class.
class DevicePhotoStore extends ChangeNotifier {
  DevicePhotoStore({Future<Directory> Function()? directory})
    : _directory = directory ?? getApplicationDocumentsDirectory;

  final Future<Directory> Function() _directory;

  Uint8List? _bytes;
  bool _loaded = false;

  /// The kept photo, null when there is none.
  Uint8List? get bytes => _bytes;

  /// True once [load] has run.
  bool get loaded => _loaded;

  Future<File> _file() async => File(
    '${(await _directory()).path}${Platform.pathSeparator}$kDevicePhotoFile',
  );

  /// Reads the kept photo. A missing or unreadable file, or a picture that
  /// no longer passes [checkPhotoWebp], reads as none.
  Future<void> load() async {
    Uint8List? read;
    try {
      final File file = await _file();
      if (await file.exists()) {
        final Uint8List bytes = await file.readAsBytes();
        read = checkPhotoWebp(bytes).ok ? bytes : null;
      }
    } on Object {
      read = null;
    }
    _bytes = read;
    _loaded = true;
    notifyListeners();
  }

  /// Keeps [bytes] as the photo. Returns false when the file could not be
  /// written; the photo then still shows for this run.
  Future<bool> save(Uint8List bytes) async {
    _bytes = bytes;
    _loaded = true;
    notifyListeners();
    try {
      final File file = await _file();
      final File temp = File('${file.path}.tmp');
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(file.path);
      return true;
    } on Object {
      return false;
    }
  }

  /// Forgets the photo and deletes the file.
  Future<void> clear() async {
    _bytes = null;
    _loaded = true;
    notifyListeners();
    try {
      final File file = await _file();
      if (await file.exists()) {
        await file.delete();
      }
    } on Object {
      // Nothing to do: the photo is already gone from the screen, and a
      // file that cannot be deleted is read again only to be shown.
    }
  }
}

/// The app's one device photo store. `main()` loads it; a widget test that
/// never calls main sees an empty store.
DevicePhotoStore devicePhotoStore = DevicePhotoStore();

// ---------------------------------------------------------------------------
// The server's photo routes (section 51.1).
// ---------------------------------------------------------------------------

/// Why a photo call did not do what was asked (section 51.9).
enum PhotoProblem {
  /// 503 `PHOTO_OFF`.
  photoOff,

  /// 400 `BAD_PHOTO`, or bytes refused here before sending.
  badPhoto,

  /// 413 `TOO_LARGE`.
  tooLarge,

  /// 429 `RATE_LIMITED`.
  rateLimited,

  /// No key, or 401 `NO_ACCOUNT`.
  signInAgain,

  /// 503 `SIGN_IN_OFF`.
  signInOff,

  /// 500 `STORE_FAILED`.
  storeFailed,

  /// The call threw or timed out.
  offline,

  /// Anything else.
  failed,
}

/// A value, or the reason there is none.
@immutable
class PhotoResult<T> {
  const PhotoResult.ok(T this.value) : problem = null;

  const PhotoResult.problem(PhotoProblem this.problem) : value = null;

  final T? value;
  final PhotoProblem? problem;

  bool get ok => problem == null;
}

/// Sends [bytes] to [url] with PUT, `content-type: image/webp` and the
/// bearer; answers the status and body.
typedef PhotoUpload = Future<({int status, String body})> Function(
  Uri url,
  Uint8List bytes, {
  required String bearer,
});

/// The longest an upload may take.
const Duration kPhotoUploadTimeout = Duration(seconds: 20);

/// The real [PhotoUpload] over dart:io. The bytes and the key are never
/// logged.
Future<({int status, String body})> defaultPhotoUpload(
  Uri url,
  Uint8List bytes, {
  required String bearer,
}) async {
  final HttpClient client = HttpClient()..connectionTimeout = kAccountTimeout;
  try {
    final HttpClientRequest request = await client
        .openUrl('PUT', url)
        .timeout(kAccountTimeout);
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
    request.headers.set(HttpHeaders.contentTypeHeader, 'image/webp');
    request.contentLength = bytes.length;
    request.add(bytes);
    final HttpClientResponse response = await request.close().timeout(
      kPhotoUploadTimeout,
    );
    final String body = await utf8
        .decodeStream(response)
        .timeout(kAccountTimeout);
    return (status: response.statusCode, body: body);
  } finally {
    client.close(force: true);
  }
}

/// Set by tests to stand in for [defaultPhotoUpload].
PhotoUpload? debugPhotoUploadOverride;

/// True for a photo id of section 51.1 item 2: 32 lowercase hex characters.
bool isPhotoId(String id) => RegExp(r'^[0-9a-f]{32}$').hasMatch(id);

/// The public address of photo [id] on [origin] (section 51.8), or null
/// when [id] is not a photo id.
Uri? photoUrl(Uri origin, String? id) {
  if (id == null || !isPhotoId(id)) {
    return null;
  }
  return origin.resolve('/photo/$id.webp');
}

/// The photo routes over [account]'s key, origin and transport.
class PhotoApi {
  PhotoApi(this.account, {PhotoUpload? upload})
    : _upload = upload ?? debugPhotoUploadOverride ?? defaultPhotoUpload;

  final AccountService account;
  final PhotoUpload _upload;

  /// Sends [bytes] as the player's photo; answers the new id. Bytes that do
  /// not pass [checkPhotoWebp] are refused here with no request.
  Future<PhotoResult<String>> upload(Uint8List bytes) async {
    final String? key = account.accountKey;
    if (key == null) {
      return const PhotoResult<String>.problem(PhotoProblem.signInAgain);
    }
    final PhotoCheck check = checkPhotoWebp(bytes);
    if (!check.ok) {
      return PhotoResult<String>.problem(
        check.verdict == PhotoVerdict.tooLarge
            ? PhotoProblem.tooLarge
            : PhotoProblem.badPhoto,
      );
    }
    final ({int status, String body}) answer;
    try {
      answer = await _upload(
        account.origin.resolve('/account/photo'),
        bytes,
        bearer: key,
      ).timeout(kPhotoUploadTimeout);
    } on Object {
      return const PhotoResult<String>.problem(PhotoProblem.offline);
    }
    final Map<String, Object?>? json = _json(answer.body);
    if (answer.status == 200) {
      final Object? id = json?['photo'];
      return id is String && isPhotoId(id)
          ? PhotoResult<String>.ok(id)
          : const PhotoResult<String>.problem(PhotoProblem.failed);
    }
    return PhotoResult<String>.problem(await _problem(answer.status, json));
  }

  /// Removes the player's photo; answers whether there was one.
  Future<PhotoResult<bool>> remove() async {
    final String? key = account.accountKey;
    if (key == null) {
      return const PhotoResult<bool>.problem(PhotoProblem.signInAgain);
    }
    final ({int status, String body}) answer;
    try {
      answer = await account
          .http('DELETE', account.origin.resolve('/account/photo'), bearer: key)
          .timeout(kAccountTimeout);
    } on Object {
      return const PhotoResult<bool>.problem(PhotoProblem.offline);
    }
    final Map<String, Object?>? json = _json(answer.body);
    if (answer.status == 200) {
      final Object? removed = json?['removed'];
      return removed is bool
          ? PhotoResult<bool>.ok(removed)
          : const PhotoResult<bool>.problem(PhotoProblem.failed);
    }
    return PhotoResult<bool>.problem(await _problem(answer.status, json));
  }

  Future<PhotoProblem> _problem(int status, Map<String, Object?>? json) async {
    final PhotoProblem problem = photoProblemFor(status, json?['code']);
    if (problem == PhotoProblem.signInAgain) {
      await account.forgetAccountKey();
    }
    return problem;
  }
}

/// The section 51.9 mapping of a refused answer.
PhotoProblem photoProblemFor(int status, Object? code) {
  return switch ((status, code)) {
    (401, _) => PhotoProblem.signInAgain,
    (503, 'SIGN_IN_OFF') => PhotoProblem.signInOff,
    (503, 'PHOTO_OFF') => PhotoProblem.photoOff,
    (400, 'BAD_PHOTO') => PhotoProblem.badPhoto,
    (413, _) => PhotoProblem.tooLarge,
    (429, _) => PhotoProblem.rateLimited,
    (500, 'STORE_FAILED') => PhotoProblem.storeFailed,
    _ => PhotoProblem.failed,
  };
}

Map<String, Object?>? _json(String body) {
  try {
    final Object? decoded = jsonDecode(body);
    return decoded is Map<String, Object?> ? decoded : null;
  } on FormatException {
    return null;
  }
}
