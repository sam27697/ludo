// X308, client half: the profile photo of docs/PROTOCOL.md section 51.
//
// The WebP fixtures in test/fixtures/x308 were written by libwebp 1.6 (the
// encoder library Android's own WebP writer wraps): a plain lossy file, one
// carrying an ICC profile and EXIF (the shape a phone encoder can produce
// for a wide-gamut photo), one with an alpha plane, a lossless one and an
// animated one. The app's own encoder cannot run on the test host, so the
// pipeline tests feed these through a stand-in encoder and check that what
// leaves the pipeline always passes the 51.2 rules.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/l10n/gen/app_localizations_ar.dart';
import 'package:ludo_client/l10n/gen/app_localizations_en.dart';
import 'package:ludo_client/src/photo_controls.dart';
import 'package:ludo_client/src/profile_photo.dart';
import 'package:ludo_client/src/profile_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/c721_fakes.dart';

const String kKey = 'KEY-x308-photo-0123456789abcdefghijklmnop';
const String kPhotoId = '0123456789abcdef0123456789abcdef';
const String kFriendPhoto = 'fedcba9876543210fedcba9876543210';

Uint8List fixture(String name) =>
    File('test/fixtures/x308/$name').readAsBytesSync();

/// Little-endian helpers for building test files.
List<int> le32(int v) => <int>[
  v & 0xff,
  (v >> 8) & 0xff,
  (v >> 16) & 0xff,
  (v >> 24) & 0xff,
];

List<int> chunk(String tag, List<int> data) => <int>[
  ...tag.codeUnits,
  ...le32(data.length),
  ...data,
  if (data.length.isOdd) 0,
];

Uint8List riff(List<List<int>> chunks) {
  final List<int> body = <int>[for (final List<int> c in chunks) ...c];
  return Uint8List.fromList(<int>[
    ...'RIFF'.codeUnits,
    ...le32(body.length + 4),
    ...'WEBP'.codeUnits,
    ...body,
  ]);
}

/// A lossy key frame header of [w] x [h] and [payload] bytes after it.
List<int> vp8(
  int w,
  int h, {
  int payload = 32,
  bool key = true,
  List<int> start = const <int>[0x9d, 0x01, 0x2a],
}) {
  final int length = 10 + payload;
  final int partition = 8;
  final int tag = (key ? 0 : 1) | (0 << 1) | (1 << 4) | (partition << 5);
  return <int>[
    tag & 0xff,
    (tag >> 8) & 0xff,
    (tag >> 16) & 0xff,
    ...start,
    w & 0xff,
    (w >> 8) & 0x3f,
    h & 0xff,
    (h >> 8) & 0x3f,
    ...List<int>.filled(length - 10, 0x55),
  ];
}

List<int> vp8x(int w, int h, {int flags = 0, int reserved = 0}) => <int>[
  flags,
  reserved,
  0,
  0,
  (w - 1) & 0xff,
  ((w - 1) >> 8) & 0xff,
  ((w - 1) >> 16) & 0xff,
  (h - 1) & 0xff,
  ((h - 1) >> 8) & 0xff,
  ((h - 1) >> 16) & 0xff,
];

List<String> tagsOf(Uint8List b) {
  final List<String> tags = <String>[];
  int at = 12;
  while (at + 8 <= b.length) {
    final int n =
        b[at + 4] | (b[at + 5] << 8) | (b[at + 6] << 16) | (b[at + 7] << 24);
    tags.add(String.fromCharCodes(b, at, at + 4));
    at += 8 + n + (n & 1);
  }
  return tags;
}

/// A PNG's size, from its IHDR.
(int, int) pngSize(Uint8List png) {
  final ByteData d = ByteData.sublistView(png);
  return (d.getUint32(16), d.getUint32(20));
}

Future<C721Parts> signedIn(WidgetTester tester) async {
  // The photo rules of section 53 come before a first upload and have their
  // own test (x312_photo_rules_test.dart); here they were agreed to earlier.
  SharedPreferences.setMockInitialValues(<String, Object>{
    'photo_rules_agreed': true,
  });
  final C721Parts p = C721Parts();
  p.http.setRoute(
    '/auth/google',
    200,
    jsonEncode(<String, Object?>{'name': 'Layla', 'account_key': kKey}),
  );
  await tester.runAsync(() async {
    await p.service.load();
    await p.service.signIn();
  });
  return p;
}

Widget app(Widget child, {Locale locale = const Locale('en')}) {
  return MaterialApp(
    locale: locale,
    localizationsDelegates: const <LocalizationsDelegate<Object>>[
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    home: child,
  );
}

/// Pumps, letting real async work (image decoding, files) run between
/// frames, until [done] or the budget runs out.
Future<void> settleReal(WidgetTester tester, bool Function() done) async {
  for (int i = 0; i < 200 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  await tester.pump();
}

/// A stand-in encoder that records each call and answers from [answers]
/// (the last repeats).
class FakeEncoder {
  FakeEncoder(this.answers);

  final List<Uint8List?> answers;
  final List<int> qualities = <int>[];
  final List<Uint8List> inputs = <Uint8List>[];

  Future<Uint8List?> call(Uint8List png, {required int quality}) async {
    inputs.add(png);
    qualities.add(quality);
    final int i = qualities.length - 1;
    return answers[i < answers.length ? i : answers.length - 1];
  }
}

void main() {
  tearDown(() {
    debugWebpEncoderOverride = null;
    debugPhotoPickerOverride = null;
    debugPhotoUploadOverride = null;
    devicePhotoStore = DevicePhotoStore();
  });

  group('51.2 rules on real libwebp output', () {
    test('plain lossy, lossless and alpha files pass', () {
      final PhotoCheck plain = checkPhotoWebp(fixture('plain_q75.webp'));
      expect(plain.verdict, PhotoVerdict.ok);
      expect((plain.width, plain.height), (256, 256));
      final PhotoCheck lossless = checkPhotoWebp(fixture('lossless.webp'));
      expect(lossless.verdict, PhotoVerdict.ok);
      expect((lossless.width, lossless.height), (96, 96));
      expect(
        checkPhotoWebp(fixture('alpha_q75.webp')).verdict,
        PhotoVerdict.ok,
      );
    });

    test('ICC and EXIF are refused, animation is refused', () {
      expect(
        checkPhotoWebp(fixture('icc_exif_q75.webp')).verdict,
        PhotoVerdict.metadata,
      );
      expect(
        checkPhotoWebp(fixture('animated.webp')).verdict,
        PhotoVerdict.animated,
      );
    });
  });

  group('51.2 rules on built files', () {
    test('size, container and chunk walk', () {
      final Uint8List big = riff(<List<int>>[
        chunk('VP8 ', vp8(256, 256, payload: kPhotoMaxBytes)),
      ]);
      expect(checkPhotoWebp(big).verdict, PhotoVerdict.tooLarge);
      expect(
        checkPhotoWebp(Uint8List.fromList(utf8.encode('not a picture')))
            .verdict,
        PhotoVerdict.notWebp,
      );
      final Uint8List good = riff(<List<int>>[chunk('VP8 ', vp8(256, 256))]);
      expect(checkPhotoWebp(good).verdict, PhotoVerdict.ok);
      final Uint8List wrongSize = Uint8List.fromList(good)..[4] += 1;
      expect(checkPhotoWebp(wrongSize).verdict, PhotoVerdict.notWebp);
      // A chunk that claims more than is there.
      final Uint8List cut = Uint8List.fromList(
        good.sublist(0, good.length - 4),
      );
      cut.setAll(4, le32(cut.length - 8));
      expect(checkPhotoWebp(cut).verdict, PhotoVerdict.badChunk);
      // An extra chunk of an unknown kind.
      expect(
        checkPhotoWebp(
          riff(<List<int>>[
            chunk('VP8 ', vp8(256, 256)),
            chunk('JUNK', <int>[1, 2]),
          ]),
        ).verdict,
        PhotoVerdict.badChunk,
      );
    });

    test('VP8X flags, reserved bits and canvas', () {
      Uint8List withX(
        List<int> x, [
        List<List<int>> rest = const <List<int>>[],
      ]) => riff(<List<int>>[
        chunk('VP8X', x),
        ...rest,
        chunk('VP8 ', vp8(200, 200)),
      ]);
      expect(checkPhotoWebp(withX(vp8x(200, 200))).verdict, PhotoVerdict.ok);
      expect(
        checkPhotoWebp(withX(vp8x(200, 200, flags: 0x20))).verdict,
        PhotoVerdict.metadata,
      );
      expect(
        checkPhotoWebp(withX(vp8x(200, 200, flags: 0x08))).verdict,
        PhotoVerdict.metadata,
      );
      expect(
        checkPhotoWebp(withX(vp8x(200, 200, flags: 0x04))).verdict,
        PhotoVerdict.metadata,
      );
      expect(
        checkPhotoWebp(withX(vp8x(200, 200, flags: 0x02))).verdict,
        PhotoVerdict.animated,
      );
      expect(
        checkPhotoWebp(withX(vp8x(200, 200, flags: 0x80))).verdict,
        PhotoVerdict.badChunk,
      );
      expect(
        checkPhotoWebp(withX(vp8x(200, 200, reserved: 1))).verdict,
        PhotoVerdict.badChunk,
      );
      expect(
        checkPhotoWebp(withX(vp8x(201, 200))).verdict,
        PhotoVerdict.badImage,
      );
      // ALPH needs the alpha flag.
      expect(
        checkPhotoWebp(
          withX(vp8x(200, 200), <List<int>>[
            chunk('ALPH', <int>[0]),
          ]),
        ).verdict,
        PhotoVerdict.badChunk,
      );
      expect(
        checkPhotoWebp(
          withX(vp8x(200, 200, flags: 0x10), <List<int>>[
            chunk('ALPH', <int>[0]),
          ]),
        ).verdict,
        PhotoVerdict.ok,
      );
    });

    test('VP8 header and the side rules', () {
      PhotoVerdict of(List<int> image) =>
          checkPhotoWebp(riff(<List<int>>[chunk('VP8 ', image)])).verdict;
      expect(of(vp8(256, 256, key: false)), PhotoVerdict.badImage);
      expect(
        of(vp8(256, 256, start: const <int>[0x9d, 0x01, 0x2b])),
        PhotoVerdict.badImage,
      );
      expect(of(vp8(64, 64)), PhotoVerdict.ok);
      expect(of(vp8(63, 63)), PhotoVerdict.badSize);
      expect(of(vp8(512, 512)), PhotoVerdict.ok);
      expect(of(vp8(513, 513)), PhotoVerdict.badSize);
      expect(of(vp8(256, 320)), PhotoVerdict.ok);
      expect(of(vp8(256, 321)), PhotoVerdict.badSize);
      final List<int> lossless = <int>[0x2f, ...le32((99) | (99 << 14))];
      expect(
        checkPhotoWebp(riff(<List<int>>[chunk('VP8L', lossless)])).verdict,
        PhotoVerdict.ok,
      );
      final List<int> version1 = <int>[
        0x2f,
        ...le32((99) | (99 << 14) | (1 << 29)),
      ];
      expect(
        checkPhotoWebp(riff(<List<int>>[chunk('VP8L', version1)])).verdict,
        PhotoVerdict.badImage,
      );
    });
  });

  group('the container is rebuilt with only the picture', () {
    test('ICC and EXIF are dropped and the picture kept byte for byte', () {
      final Uint8List source = fixture('icc_exif_q75.webp');
      final Uint8List clean = cleanPhotoWebp(source)!;
      expect(tagsOf(clean), <String>['VP8 ']);
      expect(checkPhotoWebp(clean).verdict, PhotoVerdict.ok);
      expect(clean.sublist(20), fixture('plain_q75.webp').sublist(20));
    });

    test('an alpha plane keeps VP8X with the alpha flag only', () {
      final Uint8List clean = cleanPhotoWebp(fixture('alpha_q75.webp'))!;
      expect(tagsOf(clean), <String>['VP8X', 'ALPH', 'VP8 ']);
      expect(clean[20], 0x10);
      expect(checkPhotoWebp(clean).verdict, PhotoVerdict.ok);
    });

    test('plain and lossless pass through unchanged', () {
      expect(
        cleanPhotoWebp(fixture('plain_q75.webp')),
        fixture('plain_q75.webp'),
      );
      expect(
        cleanPhotoWebp(fixture('lossless.webp')),
        fixture('lossless.webp'),
      );
    });

    test('an animation is not a photo', () {
      expect(cleanPhotoWebp(fixture('animated.webp')), isNull);
    });
  });

  group('the pipeline', () {
    testWidgets('a JPEG becomes a 256 px centre square, then clean WebP', (
      WidgetTester tester,
    ) async {
      final FakeEncoder encoder = FakeEncoder(<Uint8List?>[
        fixture('icc_exif_q75.webp'),
      ]);
      final PreparedPhoto result = (await tester.runAsync(
        () =>
            preparePhoto(fixture('source_480x300.jpg'), encoder: encoder.call),
      ))!;
      expect(result.ok, isTrue);
      expect(result.quality, 75);
      expect(encoder.qualities, <int>[75]);
      expect(pngSize(encoder.inputs.single), (kPhotoSide, kPhotoSide));
      expect(tagsOf(result.bytes!), <String>['VP8 ']);
      expect(checkPhotoWebp(result.bytes!).ok, isTrue);
      // The red band sits in the middle of the source; a centre square keeps
      // it in the middle and the blue at the edges.
      final ByteData pixels = (await tester.runAsync<ByteData?>(() async {
        final ui.Codec codec = await ui.instantiateImageCodec(
          encoder.inputs.single,
        );
        final ui.Image image = (await codec.getNextFrame()).image;
        final ByteData? data = await image.toByteData();
        image.dispose();
        codec.dispose();
        return data;
      }))!;
      int red(int x, int y) => pixels.getUint8((y * kPhotoSide + x) * 4);
      int blue(int x, int y) => pixels.getUint8((y * kPhotoSide + x) * 4 + 2);
      expect(red(128, 128), greaterThan(180));
      expect(blue(128, 128), lessThan(80));
      expect(blue(4, 128), greaterThan(150));
      expect(blue(251, 128), greaterThan(150));
    });

    testWidgets('quality steps down while the photo is over 64 KB', (
      WidgetTester tester,
    ) async {
      final Uint8List big = riff(<List<int>>[
        chunk('VP8 ', vp8(256, 256, payload: kPhotoMaxBytes)),
      ]);
      final FakeEncoder encoder = FakeEncoder(<Uint8List?>[
        big,
        big,
        fixture('plain_q75.webp'),
      ]);
      final PreparedPhoto result = (await tester.runAsync(
        () =>
            preparePhoto(fixture('source_480x300.jpg'), encoder: encoder.call),
      ))!;
      expect(encoder.qualities, <int>[75, 65, 55]);
      expect(result.quality, 55);
      expect(result.bytes!.length, lessThanOrEqualTo(kPhotoMaxBytes));
    });

    testWidgets('too large at every quality, a failed encoder, a bad source', (
      WidgetTester tester,
    ) async {
      final Uint8List big = riff(<List<int>>[
        chunk('VP8 ', vp8(256, 256, payload: kPhotoMaxBytes)),
      ]);
      final FakeEncoder always = FakeEncoder(<Uint8List?>[big]);
      final PreparedPhoto tooLarge = (await tester.runAsync(
        () => preparePhoto(fixture('source_480x300.jpg'), encoder: always.call),
      ))!;
      expect(tooLarge.problem, PhotoPrepareProblem.tooLarge);
      expect(always.qualities, kPhotoQualities);

      final FakeEncoder none = FakeEncoder(<Uint8List?>[null]);
      final PreparedPhoto failed = (await tester.runAsync(
        () => preparePhoto(fixture('source_480x300.jpg'), encoder: none.call),
      ))!;
      expect(failed.problem, PhotoPrepareProblem.encodeFailed);

      final FakeEncoder animated = FakeEncoder(<Uint8List?>[
        fixture('animated.webp'),
      ]);
      final PreparedPhoto moving = (await tester.runAsync(
        () =>
            preparePhoto(fixture('source_480x300.jpg'), encoder: animated.call),
      ))!;
      expect(moving.problem, PhotoPrepareProblem.encodeFailed);

      final FakeEncoder unused = FakeEncoder(<Uint8List?>[
        fixture('plain_q75.webp'),
      ]);
      final PreparedPhoto unreadable = (await tester.runAsync(
        () => preparePhoto(
          Uint8List.fromList(utf8.encode('not a picture at all')),
          encoder: unused.call,
        ),
      ))!;
      expect(unreadable.problem, PhotoPrepareProblem.unreadable);
      expect(unused.qualities, isEmpty);
    });
  });

  group('upload and remove', () {
    test('the real upload sends PUT, image/webp, the bearer and the bytes', () {
      // The widget binding swaps in a fake HttpClient; this runs the real one.
      return HttpOverrides.runWithHttpOverrides(realUpload, _RealHttp());
    });

    testWidgets('PhotoApi: url, bearer, the new id; nothing without a key', (
      WidgetTester tester,
    ) async {
      final C721Parts p = await signedIn(tester);
      final List<(Uri, Uint8List, String)> sent = <(Uri, Uint8List, String)>[];
      final PhotoApi api = PhotoApi(
        p.service,
        upload: (Uri url, Uint8List bytes, {required String bearer}) async {
          sent.add((url, bytes, bearer));
          return (
            status: 200,
            body: jsonEncode(<String, Object?>{'photo': kPhotoId}),
          );
        },
      );
      final PhotoResult<String> ok = (await tester.runAsync(
        () => api.upload(fixture('plain_q75.webp')),
      ))!;
      expect(ok.value, kPhotoId);
      expect(sent.single.$1, kC721Origin.resolve('/account/photo'));
      expect(sent.single.$3, kKey);

      // Bytes that break 51.2 never leave the phone.
      final PhotoResult<String> refused = (await tester.runAsync(
        () => api.upload(fixture('icc_exif_q75.webp')),
      ))!;
      expect(refused.problem, PhotoProblem.badPhoto);
      expect(sent, hasLength(1));

      // A bad id in a 200 is a failure, not a photo.
      final PhotoApi odd = PhotoApi(
        p.service,
        upload: (Uri url, Uint8List bytes, {required String bearer}) async =>
            (status: 200, body: '{"photo":"../../etc"}'),
      );
      expect(
        (await tester.runAsync(() => odd.upload(fixture('plain_q75.webp'))))!
            .problem,
        PhotoProblem.failed,
      );

      // A thrown call is offline.
      final PhotoApi down = PhotoApi(
        p.service,
        upload: (Uri url, Uint8List bytes, {required String bearer}) =>
            Future<({int status, String body})>.error(
              const SocketException('down'),
            ),
      );
      expect(
        (await tester.runAsync(() => down.upload(fixture('plain_q75.webp'))))!
            .problem,
        PhotoProblem.offline,
      );
    });

    test('every 51.9 refusal maps to its problem and words', () {
      final AppLocalizations en = AppLocalizationsEn();
      final AppLocalizations ar = AppLocalizationsAr();
      final Map<(int, String), (PhotoProblem, String)> table =
          <(int, String), (PhotoProblem, String)>{
            (503, 'PHOTO_OFF'): (PhotoProblem.photoOff, en.photoErrorOff),
            (400, 'BAD_PHOTO'): (PhotoProblem.badPhoto, en.photoErrorBad),
            (413, 'TOO_LARGE'): (PhotoProblem.tooLarge, en.photoErrorTooLarge),
            (429, 'RATE_LIMITED'): (
              PhotoProblem.rateLimited,
              en.photoErrorRateLimited,
            ),
            (401, 'NO_ACCOUNT'): (
              PhotoProblem.signInAgain,
              en.profileSignInAgainTitle,
            ),
            (503, 'SIGN_IN_OFF'): (PhotoProblem.signInOff, en.profileSignInOff),
            (500, 'STORE_FAILED'): (
              PhotoProblem.storeFailed,
              en.photoErrorStore,
            ),
            (500, 'OTHER'): (PhotoProblem.failed, en.profileFailed),
          };
      table.forEach(((int, String) key, (PhotoProblem, String) want) {
        final PhotoProblem problem = photoProblemFor(key.$1, key.$2);
        expect(problem, want.$1, reason: '$key');
        expect(photoProblemText(en, problem), want.$2, reason: '$key');
        expect(photoProblemText(ar, problem), isNotEmpty);
        expect(photoProblemText(ar, problem), isNot(want.$2));
      });
      expect(photoProblemText(en, PhotoProblem.offline), en.profileOffline);
    });

    testWidgets('401 forgets the key; DELETE carries the bearer', (
      WidgetTester tester,
    ) async {
      final C721Parts p = await signedIn(tester);
      p.http.setRoute(
        '/account/photo',
        200,
        jsonEncode(<String, Object?>{'removed': true}),
      );
      final PhotoApi api = PhotoApi(
        p.service,
        upload: (Uri url, Uint8List bytes, {required String bearer}) async =>
            (status: 401, body: '{"code":"NO_ACCOUNT"}'),
      );
      final PhotoResult<bool> removed = (await tester.runAsync(api.remove))!;
      expect(removed.value, isTrue);
      final HttpCall delete = p.http.to('/account/photo').single;
      expect(delete.method, 'DELETE');
      expect(delete.bearer, kKey);
      expect(delete.jsonBody, isNull);

      final PhotoResult<String> dead = (await tester.runAsync(
        () => api.upload(fixture('plain_q75.webp')),
      ))!;
      expect(dead.problem, PhotoProblem.signInAgain);
      expect(p.service.accountKey, isNull);
      // With no key nothing is sent at all.
      final int before = p.http.calls.length;
      expect(
        (await tester.runAsync(api.remove))!.problem,
        PhotoProblem.signInAgain,
      );
      expect(p.http.calls.length, before);
    });
  });

  group('the photo kept on the device', () {
    test('save, read back in a new store, clear', () async {
      final Directory dir = await Directory.systemTemp.createTemp('x308');
      addTearDown(() => dir.delete(recursive: true));
      final DevicePhotoStore store = DevicePhotoStore(
        directory: () async => dir,
      );
      await store.load();
      expect(store.bytes, isNull);
      final Uint8List bytes = fixture('plain_q75.webp');
      expect(await store.save(bytes), isTrue);
      final File file = File('${dir.path}/$kDevicePhotoFile');
      expect(file.readAsBytesSync(), bytes);
      final DevicePhotoStore again = DevicePhotoStore(
        directory: () async => dir,
      );
      await again.load();
      expect(again.bytes, bytes);
      await again.clear();
      expect(file.existsSync(), isFalse);
      expect(again.bytes, isNull);
    });

    test('a file that is not a photo reads as none', () async {
      final Directory dir = await Directory.systemTemp.createTemp('x308');
      addTearDown(() => dir.delete(recursive: true));
      File('${dir.path}/$kDevicePhotoFile').writeAsBytesSync(<int>[1, 2, 3]);
      final DevicePhotoStore store = DevicePhotoStore(
        directory: () async => dir,
      );
      await store.load();
      expect(store.bytes, isNull);
    });

    testWidgets('a guest picks a photo: kept on the phone, nothing sent', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final C721Parts p = C721Parts();
      await tester.runAsync(p.service.load);
      final int before = p.http.calls.length;
      final Directory dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('x308'),
      ))!;
      addTearDown(() => dir.deleteSync(recursive: true));
      final DevicePhotoStore store = DevicePhotoStore(
        directory: () async => dir,
      );
      final List<PhotoSource> asked = <PhotoSource>[];
      debugPhotoPickerOverride = (PhotoSource source) async {
        asked.add(source);
        return fixture('source_480x300.jpg');
      };
      final FakeEncoder encoder = FakeEncoder(<Uint8List?>[
        fixture('plain_q75.webp'),
      ]);
      debugWebpEncoderOverride = encoder.call;
      int uploads = 0;
      debugPhotoUploadOverride =
          (Uri url, Uint8List bytes, {required String bearer}) async {
            uploads += 1;
            return (status: 500, body: '{}');
          };
      await tester.pumpWidget(
        app(
          Scaffold(
            body: DevicePhotoRow(name: 'Layla', store: store),
          ),
        ),
      );
      expect(find.text(AppLocalizationsEn().photoGuestNote), findsOneWidget);
      expect(find.text('Add photo'), findsOneWidget);
      expect(find.byKey(const Key('device-photo-remove')), findsNothing);

      await tester.tap(find.byKey(const Key('device-photo-choose')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('photo-source-camera')));
      await tester.pump();
      await settleReal(tester, () => store.bytes != null);
      await settleReal(
        tester,
        () => find.text('Photo saved on this phone.').evaluate().isNotEmpty,
      );
      expect(asked, <PhotoSource>[PhotoSource.camera]);
      expect(store.bytes, fixture('plain_q75.webp'));
      expect(
        File('${dir.path}/$kDevicePhotoFile').readAsBytesSync(),
        fixture('plain_q75.webp'),
      );
      expect(find.text('Photo saved on this phone.'), findsOneWidget);
      expect(find.text('Change photo'), findsOneWidget);
      expect(uploads, 0);
      expect(p.http.calls.length, before);

      await tester.tap(find.byKey(const Key('device-photo-remove')));
      await settleReal(
        tester,
        () => find.text('Photo removed.').evaluate().isNotEmpty,
      );
      expect(store.bytes, isNull);
      expect(find.text('Photo removed.'), findsOneWidget);
      expect(find.text('Add photo'), findsOneWidget);
    });

    testWidgets('the guest note reads in Arabic, right to left', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        app(
          const Scaffold(body: DevicePhotoRow(name: 'ليلى')),
          locale: const Locale('ar'),
        ),
      );
      final Finder note = find.byKey(const Key('device-photo-note'));
      expect(
        tester.widget<Text>(note).data,
        AppLocalizationsAr().photoGuestNote,
      );
      expect(Directionality.of(tester.element(note)), TextDirection.rtl);
    });
  });

  group('the profile screen', () {
    Map<String, Object?> profileBody({String? photo}) => <String, Object?>{
      'name': 'Layla',
      'friend_code': 'K7M2Q9XA',
      'level': 3,
      'points': 230,
      'next_level_points': 450,
      'wins': 4,
      'losses': 2,
      'games': 6,
      'history': <Object?>[],
      'photo': ?photo,
    };

    Future<C721Parts> pumpProfile(WidgetTester tester, {String? photo}) async {
      final C721Parts p = await signedIn(tester);
      p.http.setRoute(
        '/account/profile',
        200,
        jsonEncode(profileBody(photo: photo)),
      );
      p.http.setRoute(
        '/account/friends',
        200,
        jsonEncode(<String, Object?>{
          'friends': <Object?>[
            <String, Object?>{
              'id': '0123456789abcdef',
              'name': 'Karim',
              'level': 5,
              'photo': kFriendPhoto,
            },
            <String, Object?>{
              'id': '1123456789abcdef',
              'name': 'Zozo',
              'level': 1,
            },
          ],
        }),
      );
      tester.view.physicalSize = const Size(800, 4000);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final Directory dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('x308'),
      ))!;
      addTearDown(() => dir.deleteSync(recursive: true));
      devicePhotoStore = DevicePhotoStore(directory: () async => dir);
      await tester.pumpWidget(app(ProfileScreen(account: p.service)));
      await tester.pumpAndSettle();
      return p;
    }

    Iterable<Image> images(WidgetTester tester) =>
        tester.widgetList<Image>(find.byKey(const Key('photo-avatar-image')));

    testWidgets('photos from the server show, sized for the cache', (
      WidgetTester tester,
    ) async {
      await pumpProfile(tester, photo: kPhotoId);
      final List<String> urls = <String>[
        for (final Image image in images(tester))
          ((image.image as ResizeImage).imageProvider as NetworkImage).url,
      ];
      expect(urls, <String>[
        kC721Origin.resolve('/photo/$kPhotoId.webp').toString(),
        kC721Origin.resolve('/photo/$kFriendPhoto.webp').toString(),
      ]);
      final ResizeImage own = images(tester).first.image as ResizeImage;
      expect(own.width, 128);
      expect(find.text('Change photo'), findsOneWidget);
      expect(find.byKey(const Key('profile-photo-remove')), findsOneWidget);
      // Zozo has no photo: the letter stands in.
      expect(find.text('Z'), findsOneWidget);
    });

    testWidgets('upload: preparing, sending, then the new photo', (
      WidgetTester tester,
    ) async {
      final C721Parts p = await pumpProfile(tester);
      expect(find.text('Add photo'), findsOneWidget);
      expect(find.byKey(const Key('profile-photo-remove')), findsNothing);
      debugPhotoPickerOverride = (PhotoSource source) async =>
          fixture('source_480x300.jpg');
      debugWebpEncoderOverride = FakeEncoder(<Uint8List?>[
        fixture('icc_exif_q75.webp'),
      ]).call;
      final Completer<({int status, String body})> answer =
          Completer<({int status, String body})>();
      final List<Uint8List> sent = <Uint8List>[];
      debugPhotoUploadOverride =
          (Uri url, Uint8List bytes, {required String bearer}) {
            sent.add(bytes);
            return answer.future;
          };
      // Rebuild so the screen's PhotoApi picks up the stand-in upload.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(app(ProfileScreen(account: p.service)));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('profile-photo-change')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('photo-source-gallery')));
      await tester.pump();
      expect(find.text('Preparing your photo…'), findsOneWidget);
      await settleReal(tester, () => sent.isNotEmpty);
      expect(find.text('Sending your photo…'), findsOneWidget);
      expect(tagsOf(sent.single), <String>['VP8 ']);
      answer.complete((
        status: 200,
        body: jsonEncode(<String, Object?>{'photo': kPhotoId}),
      ));
      await settleReal(tester, () => devicePhotoStore.bytes != null);
      expect(
        find.text('Photo saved. Other players see it beside your name.'),
        findsOneWidget,
      );
      expect(find.text('Change photo'), findsOneWidget);
      expect(devicePhotoStore.bytes, sent.single);
    });

    testWidgets('a refused upload says why in words', (
      WidgetTester tester,
    ) async {
      debugPhotoPickerOverride = (PhotoSource source) async =>
          fixture('source_480x300.jpg');
      debugWebpEncoderOverride = FakeEncoder(<Uint8List?>[
        fixture('plain_q75.webp'),
      ]).call;
      debugPhotoUploadOverride = (
        Uri url,
        Uint8List bytes, {
        required String bearer,
      }) async => (status: 503, body: '{"code":"PHOTO_OFF"}');
      await pumpProfile(tester);
      await tester.tap(find.byKey(const Key('profile-photo-change')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('photo-source-gallery')));
      await tester.pump();
      await settleReal(
        tester,
        () => find
            .text('Photos are switched off on the server right now.')
            .evaluate()
            .isNotEmpty,
      );
      expect(
        find.text('Photos are switched off on the server right now.'),
        findsOneWidget,
      );
      expect(devicePhotoStore.bytes, isNull);
    });

    testWidgets('remove sends DELETE and drops the photo', (
      WidgetTester tester,
    ) async {
      final C721Parts p = await pumpProfile(tester, photo: kPhotoId);
      p.http.setRoute(
        '/account/photo',
        200,
        jsonEncode(<String, Object?>{'removed': true}),
      );
      await tester.tap(find.byKey(const Key('profile-photo-remove')));
      await settleReal(
        tester,
        () => find.text('Photo removed.').evaluate().isNotEmpty,
      );
      expect(p.http.to('/account/photo').single.method, 'DELETE');
      expect(find.text('Add photo'), findsOneWidget);
      // Only Karim's photo is left on screen.
      expect(images(tester), hasLength(1));
    });

    testWidgets('a picker that cannot open says so', (
      WidgetTester tester,
    ) async {
      debugPhotoPickerOverride = (PhotoSource source) async =>
          throw StateError('no camera');
      await pumpProfile(tester);
      final List<FlutterErrorDetails> reported = <FlutterErrorDetails>[];
      final void Function(FlutterErrorDetails)? previous = FlutterError.onError;
      FlutterError.onError = reported.add;
      await tester.tap(find.byKey(const Key('profile-photo-change')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('photo-source-camera')));
      await tester.pumpAndSettle();
      FlutterError.onError = previous;
      expect(
        find.text('Could not open your photos. Try again.'),
        findsOneWidget,
      );
      expect(reported, hasLength(1));
    });
  });
}

class _RealHttp extends HttpOverrides {}

Future<void> realUpload() async {
  final HttpServer server = await HttpServer.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  final Completer<Map<String, Object?>> seen =
      Completer<Map<String, Object?>>();
  server.listen((HttpRequest request) async {
    final BytesBuilder body = BytesBuilder();
    await request.forEach(body.add);
    seen.complete(<String, Object?>{
      'method': request.method,
      'path': request.uri.path,
      'type': request.headers.value(HttpHeaders.contentTypeHeader),
      'auth': request.headers.value(HttpHeaders.authorizationHeader),
      'length': request.headers.contentLength,
      'body': body.takeBytes(),
    });
    request.response
      ..statusCode = 200
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(<String, Object?>{'photo': kPhotoId}));
    await request.response.close();
  });
  final Uint8List bytes = fixture('plain_q75.webp');
  final ({int status, String body}) answer = await defaultPhotoUpload(
    Uri.parse('http://127.0.0.1:${server.port}/account/photo'),
    bytes,
    bearer: kKey,
  );
  await server.close(force: true);
  final Map<String, Object?> request = await seen.future;
  expect(request['method'], 'PUT');
  expect(request['path'], '/account/photo');
  expect(request['type'], 'image/webp');
  expect(request['auth'], 'Bearer $kKey');
  expect(request['length'], bytes.length);
  expect(request['body'], bytes);
  expect(answer.status, 200);
  expect(jsonDecode(answer.body), <String, Object?>{'photo': kPhotoId});
}
