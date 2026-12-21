// Proof for docs/PROTOCOL.md section 51.1, 51.2 and 51.4 (order X308): the
// profile photo. The WebP check on samples built here as bytes, the upload
// and delete routes and their auth, the public photo path and its traversal
// refusals, replace and delete removing the old file, account deletion and
// admin moderation removing the photo, and old clients seeing the frames they
// knew when no photo is set.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ludo_server/ludo_server.dart';
import 'package:test/test.dart';

import 'support/x266a_harness.dart'
    show AdminRig, AdminSession, Res, adminSub, writeTokenPattern;
import 'support/x305_harness.dart' show accountKeyFor;
import 'support/x308_harness.dart';

const String _file = 'x308_photo_test.dart';
final RegExp _idShape = RegExp(r'^[0-9a-f]{32}$');

void main() {
  group('51.2 the WebP check', () {
    final Map<String, (Uint8List, WebpVerdict)> cases =
        <String, (Uint8List, WebpVerdict)>{
      'lossy VP8 256x256': (lossy(256, 256), WebpVerdict.ok),
      'lossless VP8L 128x128': (lossless(128, 128), WebpVerdict.ok),
      'extended VP8X + VP8 512x512': (extended(512, 512), WebpVerdict.ok),
      'extended VP8X + ALPH + VP8 64x64': (
        extendedAlpha(64, 64),
        WebpVerdict.ok
      ),
      'near square 320x256 (5:4)': (lossy(320, 256), WebpVerdict.ok),
      'bad magic RIFX': (
        Uint8List.fromList(
            <int>[...ascii.encode('RIFX'), ...lossy(256, 256).sublist(4)]),
        WebpVerdict.notWebp
      ),
      'bad form type WEBQ': (
        Uint8List.fromList(<int>[
          ...lossy(256, 256).sublist(0, 8),
          ...ascii.encode('WEBQ'),
          ...lossy(256, 256).sublist(12),
        ]),
        WebpVerdict.notWebp
      ),
      'RIFF size one too large': (
        riff(<List<int>>[chunk('VP8 ', vp8Data(256, 256))], sizeDelta: 1),
        WebpVerdict.notWebp
      ),
      'truncated in the image chunk': (
        _withSize(lossy(256, 256).sublist(0, 30)),
        WebpVerdict.badChunk
      ),
      'truncated to the header': (
        Uint8List.fromList(lossy(256, 256).sublist(0, 16)),
        WebpVerdict.notWebp
      ),
      'empty': (Uint8List(0), WebpVerdict.notWebp),
      'oversize 64 KB + 1': (
        Uint8List(maxPhotoBytes + 1),
        WebpVerdict.tooLarge
      ),
      'too small 63x63': (lossy(63, 63), WebpVerdict.badSize),
      'too large 513x513': (lossless(513, 513), WebpVerdict.badSize),
      'not square-ish 512x256': (lossy(512, 256), WebpVerdict.badSize),
      'not square-ish 100x126': (lossless(100, 126), WebpVerdict.badSize),
      'animated flag': (
        riff(<List<int>>[
          chunk('VP8X', vp8xData(256, 256, flags: 0x02)),
          chunk('VP8 ', vp8Data(256, 256)),
        ]),
        WebpVerdict.animated
      ),
      'ANIM chunk': (
        riff(<List<int>>[
          chunk('VP8X', vp8xData(256, 256)),
          chunk('ANIM', <int>[0, 0, 0, 0, 0, 0]),
        ]),
        WebpVerdict.animated
      ),
      'EXIF flag': (
        riff(<List<int>>[
          chunk('VP8X', vp8xData(256, 256, flags: 0x08)),
          chunk('VP8 ', vp8Data(256, 256)),
        ]),
        WebpVerdict.metadata
      ),
      'EXIF chunk (could hold a location)': (
        riff(<List<int>>[
          chunk('VP8X', vp8xData(256, 256)),
          chunk('VP8 ', vp8Data(256, 256)),
          chunk('EXIF', <int>[1, 2, 3, 4]),
        ]),
        WebpVerdict.metadata
      ),
      'unknown chunk': (
        riff(<List<int>>[
          chunk('VP8 ', vp8Data(256, 256)),
          chunk('ZZZZ', <int>[1, 2]),
        ]),
        WebpVerdict.badChunk
      ),
      'two image chunks': (
        riff(<List<int>>[
          chunk('VP8 ', vp8Data(256, 256)),
          chunk('VP8 ', vp8Data(256, 256)),
        ]),
        WebpVerdict.badChunk
      ),
      'VP8X with no image': (
        riff(<List<int>>[chunk('VP8X', vp8xData(256, 256))]),
        WebpVerdict.badChunk
      ),
      'VP8X canvas not the image size': (
        riff(<List<int>>[
          chunk('VP8X', vp8xData(300, 300)),
          chunk('VP8 ', vp8Data(256, 256)),
        ]),
        WebpVerdict.badImage
      ),
      'ALPH without the alpha flag': (
        riff(<List<int>>[
          chunk('VP8X', vp8xData(64, 64)),
          chunk('ALPH', <int>[0, 1]),
          chunk('VP8 ', vp8Data(64, 64)),
        ]),
        WebpVerdict.badChunk
      ),
      'VP8 not a key frame': (
        riff(<List<int>>[chunk('VP8 ', vp8Data(256, 256, keyFrame: false))]),
        WebpVerdict.badImage
      ),
      'VP8 partition longer than the chunk': (
        riff(<List<int>>[
          chunk('VP8 ', vp8Data(256, 256).sublist(0, 20)),
        ]),
        WebpVerdict.badImage
      ),
      'VP8L bad signature': (
        riff(<List<int>>[chunk('VP8L', vp8lData(256, 256, signature: 0x2e))]),
        WebpVerdict.badImage
      ),
      'VP8L unknown version': (
        riff(<List<int>>[chunk('VP8L', vp8lData(256, 256, version: 1))]),
        WebpVerdict.badImage
      ),
      'a PNG': (
        Uint8List.fromList(<int>[
          0x89,
          0x50,
          0x4e,
          0x47,
          0x0d,
          0x0a,
          0x1a,
          0x0a,
          ...List<int>.filled(40, 0)
        ]),
        WebpVerdict.notWebp
      ),
    };
    cases.forEach((String name, (Uint8List, WebpVerdict) c) {
      test(name, () {
        final WebpCheck got = checkWebp(c.$1);
        expect(got.verdict, c.$2,
            reason: '$name: expected ${c.$2}, got ${got.verdict} '
                '(${got.width}x${got.height}). ${x308Repro(_file, name)}');
      });
    });

    test('sizes are read from each header kind', () {
      expect(checkWebp(lossy(300, 256)).width, 300);
      expect(checkWebp(lossy(300, 256)).height, 256);
      expect(checkWebp(lossless(77, 90)).width, 77);
      expect(checkWebp(lossless(77, 90)).height, 90);
      expect(checkWebp(extended(511, 500)).width, 511);
    });

    test('every prefix of a good file is refused, none throws', () {
      final Uint8List good = extendedAlpha(200, 200);
      for (int n = 0; n < good.length; n++) {
        final WebpCheck got = checkWebp(good.sublist(0, n));
        expect(got.ok, isFalse, reason: 'prefix of $n bytes');
        final WebpCheck sized = checkWebp(_withSize(good.sublist(0, n)));
        expect(sized.ok, isFalse, reason: 'prefix of $n bytes, size fixed');
      }
    });
  });

  group('51.1 the routes', () {
    late X308Rig rig;
    setUp(() async => rig = await X308Rig.start());
    tearDown(() async => rig.close());

    test('upload needs a key: none, malformed and unknown are 401', () async {
      final X308Res none = await rig.putPhoto(null, lossy(256, 256));
      expect(none.status, 401, reason: none.shown);
      expect(none.map['code'], 'NO_ACCOUNT');
      final X308Res bad = await rig.request('PUT', '/account/photo',
          body: lossy(256, 256),
          headers: <String, String>{
            'authorization': 'Bearer ${'A' * 43}',
            'content-type': 'image/webp',
          });
      expect(bad.status, 401, reason: bad.shown);
      final X308Res del = await rig.deletePhoto(null);
      expect(del.status, 401, reason: del.shown);
      expect(rig.photoFiles(), isEmpty);
    });

    test('a good upload is stored, shown on the profile and served', () async {
      final X308Acct a = rig.account('p1');
      final Uint8List bytes = lossy(256, 256);
      final X308Res put = await rig.putPhoto(a, bytes);
      expect(put.status, 200, reason: put.shown);
      expect(put.map.keys.toSet(), <String>{'photo'});
      final String id = put.map['photo']! as String;
      expect(id, matches(_idShape));
      expect(rig.photoFiles(), <String>['$id.webp']);
      expect(rig.file(a.hash)['photo'], id);

      final X308Res profile = await rig.get('/account/profile', as: a);
      expect(profile.status, 200);
      expect(profile.map['photo'], id);

      final X308Res served = await rig.get('/photo/$id.webp');
      expect(served.status, 200, reason: served.shown);
      expect(served.bytes, bytes);
      expect(served.header('content-type'), 'image/webp');
      expect(served.header('cache-control'),
          'public, max-age=31536000, immutable');
      expect(served.header('x-content-type-options'), 'nosniff');
      final X308Res head = await rig.request('HEAD', '/photo/$id.webp');
      expect(head.status, 200);
      expect(head.bytes, isEmpty);
    });

    test('lossless and extended uploads are accepted too', () async {
      final X308Acct a = rig.account('p2');
      for (final Uint8List bytes in <Uint8List>[
        lossless(128, 128),
        extended(512, 512),
        extendedAlpha(64, 64),
      ]) {
        final X308Res put = await rig.putPhoto(a, bytes);
        expect(put.status, 200, reason: put.shown);
      }
    });

    test('bad uploads are 400 BAD_PHOTO or 413, and store nothing', () async {
      final X308Acct a = rig.account('p3');
      final X308Res type =
          await rig.putPhoto(a, lossy(256, 256), type: 'image/png');
      expect(type.status, 400, reason: type.shown);
      expect(type.map['code'], 'BAD_PHOTO');
      final X308Res magic = await rig.putPhoto(
          a,
          Uint8List.fromList(
              <int>[...ascii.encode('RIFX'), ...lossy(256, 256).sublist(4)]));
      expect(magic.status, 400);
      expect(magic.map['code'], 'BAD_PHOTO');
      final X308Res dims = await rig.putPhoto(a, lossy(40, 40));
      expect(dims.status, 400);
      final X308Res trunc =
          await rig.putPhoto(a, lossy(256, 256).sublist(0, 25));
      expect(trunc.status, 400);
      final X308Res big = await rig.putPhoto(a, Uint8List(maxPhotoBytes + 1));
      expect(big.status, 413, reason: big.shown);
      expect(big.map['code'], 'TOO_LARGE');
      expect(rig.photoFiles(), isEmpty);
      expect(rig.file(a.hash).containsKey('photo'), isFalse);
    });

    test('a replace removes the old file, and the old address is 404',
        () async {
      final X308Acct a = rig.account('p4');
      final String first =
          (await rig.putPhoto(a, lossy(256, 256))).map['photo']! as String;
      final String second =
          (await rig.putPhoto(a, lossless(200, 200))).map['photo']! as String;
      expect(second, isNot(first));
      expect(rig.photoFiles(), <String>['$second.webp']);
      expect((await rig.get('/photo/$first.webp')).status, 404);
      expect((await rig.get('/photo/$second.webp')).status, 200);
    });

    test('DELETE removes the photo; a second DELETE says false', () async {
      final X308Acct a = rig.account('p5');
      final String id =
          (await rig.putPhoto(a, lossy(256, 256))).map['photo']! as String;
      final X308Res del = await rig.deletePhoto(a);
      expect(del.status, 200, reason: del.shown);
      expect(del.map, <String, Object?>{'removed': true});
      expect(rig.photoFiles(), isEmpty);
      expect((await rig.get('/photo/$id.webp')).status, 404);
      final X308Res profile = await rig.get('/account/profile', as: a);
      expect(profile.map.containsKey('photo'), isFalse);
      final X308Res again = await rig.deletePhoto(a);
      expect(again.map, <String, Object?>{'removed': false});
    });

    test('other methods are 405 with the allow header', () async {
      final X308Acct a = rig.account('p6');
      final X308Res get = await rig.get('/account/photo', as: a);
      expect(get.status, 405);
      expect(get.header('allow'), 'PUT, DELETE');
      final X308Res post = await rig.request('POST', '/account/photo',
          headers: a.auth, body: lossy(256, 256));
      expect(post.status, 405);
      final X308Res postPhoto =
          await rig.request('POST', '/photo/${'a' * 32}.webp');
      expect(postPhoto.status, 405);
      expect(postPhoto.header('allow'), 'GET, HEAD');
    });

    test('the seventh upload in an hour is 429, the hour after is fine',
        () async {
      final X308Acct a = rig.account('p7');
      for (int i = 0; i < 6; i++) {
        rig.clock.advance(const Duration(seconds: 7));
        final X308Res put = await rig.putPhoto(a, lossy(256, 256));
        expect(put.status, 200, reason: 'upload ${i + 1}: ${put.shown}');
      }
      rig.clock.advance(const Duration(seconds: 7));
      final X308Res seventh = await rig.putPhoto(a, lossy(256, 256));
      expect(seventh.status, 429, reason: seventh.shown);
      expect(seventh.map['code'], 'RATE_LIMITED');
      expect(rig.photoFiles().length, 1, reason: 'only the latest is kept');
      final X308Acct b = rig.account('p7b');
      final X308Res other = await rig.putPhoto(b, lossy(256, 256));
      expect(other.status, 200, reason: 'the window is per account');
      rig.clock.advance(const Duration(hours: 1));
      final X308Res later = await rig.putPhoto(a, lossy(256, 256));
      expect(later.status, 200, reason: later.shown);
    });

    test('traversal and look-alike paths are 404 and read nothing', () async {
      final X308Acct a = rig.account('p8');
      final Uint8List photo = lossy(256, 256);
      final String id = (await rig.putPhoto(a, photo)).map['photo']! as String;
      for (final String path in <String>[
        '/photo/',
        '/photo/../accounts/${a.hash}',
        '/photo/..%2Faccounts%2F${a.hash}',
        '/photo/%2e%2e%2f%2e%2e%2fetc%2fpasswd',
        '/photo/${id.toUpperCase()}.webp',
        '/photo/${id.substring(1)}.webp',
        '/photo/${id}0.webp',
        '/photo/$id.webp/',
        '/photo/$id.png',
        '/photo/$id',
        '/photo/$id.webp%00',
        '/photo/.probe.webp',
        '/photo/${a.hash}.webp',
      ]) {
        final X308Res res = await rig.request('GET', path, rawPath: true);
        expect(res.status, 404, reason: '$path: ${res.shown}');
        // A path the HTTP layer normalises out of /photo/ gets the site's
        // own 404 page; none gets an image.
        expect(res.header('content-type'), isNot('image/webp'), reason: path);
        expect(res.bytes, isNot(photo), reason: path);
      }
    });

    test('a friend sees the photo in the friend list', () async {
      final X308Acct a = rig.account('p9');
      final X308Acct b = rig.account('p9b');
      expect(rig.store!.addFriend(a.hash, b.hash), FriendAdd.added);
      final X308Res before = await rig.get('/account/friends', as: a);
      final Map<String, Object?> entry =
          (before.map['friends']! as List<Object?>).single!
              as Map<String, Object?>;
      expect(entry.keys.toSet(), <String>{'id', 'name', 'level'},
          reason: 'no photo, no key: the frame old clients know');
      final String id =
          (await rig.putPhoto(b, lossy(256, 256))).map['photo']! as String;
      final X308Res after = await rig.get('/account/friends', as: a);
      final Map<String, Object?> withPhoto =
          (after.map['friends']! as List<Object?>).single!
              as Map<String, Object?>;
      expect(withPhoto['photo'], id);
    });

    test('old clients: a profile without a photo has the 44.4 keys only',
        () async {
      final X308Acct a = rig.account('p10');
      final X308Res profile = await rig.get('/account/profile', as: a);
      expect(profile.map.keys.toSet(), <String>{
        'name',
        'friend_code',
        'level',
        'points',
        'next_level_points',
        'wins',
        'losses',
        'games',
        'history',
      });
    });

    test('an account file written before X308 still reads and records',
        () async {
      final X308Acct a = rig.account('p11');
      final Map<String, Object?> doc = rig.file(a.hash);
      for (final String k in doc.keys.toList()) {
        if (k == 'photo' || k.startsWith('week') || k.startsWith('prev_')) {
          doc.remove(k);
        }
      }
      File('${rig.accountDir.path}/${a.hash}')
          .writeAsStringSync(jsonEncode(doc));
      final X308Res profile = await rig.get('/account/profile', as: a);
      expect(profile.status, 200, reason: profile.shown);
      expect(profile.map.containsKey('photo'), isFalse);
      final X308Res put = await rig.putPhoto(a, lossy(256, 256));
      expect(put.status, 200, reason: put.shown);
    });

    test('account deletion deletes the photo file', () async {
      final X308Acct a = rig.account('p12');
      final X308Acct b = rig.account('p12b');
      await rig.putPhoto(a, lossy(256, 256));
      final String keep =
          (await rig.putPhoto(b, lossy(256, 256))).map['photo']! as String;
      expect(rig.photoFiles().length, 2);
      expect(rig.store!.delete('p12'), isTrue);
      expect(rig.photoFiles(), <String>['$keep.webp']);
    });

    test('log lines carry no key, hash or photo id', () async {
      final X308Acct a = rig.account('p13');
      final String id =
          (await rig.putPhoto(a, lossy(256, 256))).map['photo']! as String;
      await rig.putPhoto(a, lossy(10, 10));
      await rig.deletePhoto(a);
      for (final String line in rig.printed) {
        expect(line.contains(a.key), isFalse, reason: line);
        expect(line.contains(a.hash), isFalse, reason: line);
        expect(line.contains(id), isFalse, reason: line);
      }
      expect(
          rig.printed.any((String l) => l.contains('route=photo_put')), isTrue);
    });
  });

  group('51.1 photos off', () {
    test('no photo directory: 503 PHOTO_OFF, and /photo is 404', () async {
      final X308Rig rig = await X308Rig.start(photos: false);
      addTearDown(rig.close);
      final X308Acct a = rig.account('off1');
      final X308Res put = await rig.putPhoto(a, lossy(256, 256));
      expect(put.status, 503, reason: put.shown);
      expect(put.map['code'], 'PHOTO_OFF');
      final X308Res del = await rig.deletePhoto(a);
      expect(del.status, 503);
      expect((await rig.get('/photo/${'a' * 32}.webp')).status, 404);
    });

    test('sign-in off: 503 SIGN_IN_OFF, and /photo is 404', () async {
      final X308Rig rig = await X308Rig.start(signIn: false);
      addTearDown(rig.close);
      final X308Res put = await rig.request('PUT', '/account/photo',
          body: lossy(256, 256),
          headers: <String, String>{'content-type': 'image/webp'});
      expect(put.status, 503);
      expect(put.map['code'], 'SIGN_IN_OFF');
      expect((await rig.get('/photo/${'a' * 32}.webp')).status, 404);
    });
  });

  group('51.4 moderation', () {
    test('an admin removes a photo by id, with an audit line', () async {
      final AdminRig rig =
          await AdminRig.start('x308 moderation', photos: true);
      addTearDown(rig.close);
      final String key = await accountKeyFor(rig, 'x308-owner');
      final Directory photos =
          Directory('${rig.accountDir.parent.path}/photos');
      final HttpClientRequest req =
          await rig.client.putUrl(rig.httpUri('/account/photo'));
      req.headers.set('authorization', 'Bearer $key');
      req.headers.set('content-type', 'image/webp');
      req.headers.set('x-forwarded-for', '10.31.0.9');
      final Uint8List bytes = lossy(256, 256);
      req.contentLength = bytes.length;
      req.add(bytes);
      final HttpClientResponse res = await req.close();
      final String body = await res.transform(utf8.decoder).join();
      expect(res.statusCode, 200, reason: body);
      final String id =
          (jsonDecode(body) as Map<String, Object?>)['photo']! as String;
      expect(File('${photos.path}/$id.webp').existsSync(), isTrue);

      final AdminSession session = await rig.login();
      final Res page = await rig.get('/admin/photos', session: session);
      expect(page.status, 200, reason: page.shown);
      final String t = writeTokenPattern.firstMatch(page.body)!.group(1)!;

      final Res bad = await rig.post(
          '/admin/photos', <String, String>{'t': t, 'photo': '../../etc'},
          session: session);
      expect(bad.status, 400, reason: bad.shown);
      expect(File('${photos.path}/$id.webp').existsSync(), isTrue);

      final Res done = await rig.post(
          '/admin/photos', <String, String>{'t': t, 'photo': id},
          session: session);
      expect(done.status, 200, reason: done.shown);
      expect(File('${photos.path}/$id.webp').existsSync(), isFalse);
      final List<String> audit = File('${rig.adminDir.path}/audit.jsonl')
          .readAsLinesSync()
          .where((String l) => l.contains('"photo:$id"'))
          .toList();
      expect(audit, hasLength(1));
      final Map<String, Object?> line =
          jsonDecode(audit.single) as Map<String, Object?>;
      expect(line['before'], 'present');
      expect(line['after'], 'removed');
      expect(line['admin'], isA<String>());

      final Res noToken = await rig.post(
          '/admin/photos', <String, String>{'photo': id},
          session: session);
      expect(noToken.status, 403, reason: noToken.shown);
      final Res noSession = await rig.get('/admin/photos');
      expect(noSession.status, 404, reason: 'no session, no page');
      expect(adminSub, isNotEmpty);
    });
  });
}

/// [bytes] with the RIFF size field set to match its length, so a cut file
/// is refused for its chunks and not only for its size field.
Uint8List _withSize(List<int> bytes) {
  final Uint8List out = Uint8List.fromList(bytes);
  if (out.length >= 8) {
    final List<int> size = le32(out.length - 8);
    for (int i = 0; i < 4; i++) {
      out[4 + i] = size[i];
    }
  }
  return out;
}
