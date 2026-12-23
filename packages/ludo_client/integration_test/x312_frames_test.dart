// Frames of order 793 (X312): the league, the player sheet, a hidden row, the
// hidden player's sheet, the friends list and the photo rules, in English and
// Arabic. Same drive contract as screenshots_test.dart:
//
//   flutter drive --profile \
//     --driver=test_driver/integration_test.dart \
//     --target=integration_test/x312_frames_test.dart
//
// The account server is a fake. The one photo is drawn here and served from a
// loopback address inside the app's own process.

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/account.dart';
import 'package:ludo_client/src/account_key_store.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/hidden_players.dart';
import 'package:ludo_client/src/league_screen.dart';
import 'package:ludo_client/src/profile_photo.dart';
import 'package:ludo_client/src/profile_screen.dart';
import 'package:ludo_client/src/theme.dart' show buildAppTheme;
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/c721_fakes.dart';
import 'support/offline_seams.dart';

const String kKey = 'KEY-x312-frames-0123456789abcdefghijklmno';
const String kPhoto = '0123456789abcdef0123456789abcdef';

/// A 128 pixel picture: a sun over two hills.
Future<Uint8List> drawPicture() async {
  final ui.PictureRecorder recorder = ui.PictureRecorder();
  final Canvas canvas = Canvas(recorder);
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, 128, 128),
    Paint()..color = const Color(0xFF6EC6F2),
  );
  canvas.drawCircle(
    const Offset(88, 38),
    20,
    Paint()..color = const Color(0xFFFFC533),
  );
  canvas.drawCircle(
    const Offset(30, 130),
    58,
    Paint()..color = const Color(0xFF2E9E5B),
  );
  canvas.drawCircle(
    const Offset(104, 144),
    64,
    Paint()..color = const Color(0xFF1F7A45),
  );
  final ui.Image image = await recorder.endRecording().toImage(128, 128);
  final ByteData? png = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return png!.buffer.asUint8List();
}

/// Under plain `flutter test` nothing answers the screenshot channel. On a
/// device the plugin does, and must be left alone.
void stubScreenshotChannel(WidgetTester tester) {
  if (!kIsWeb && Platform.isAndroid) return;
  const MethodChannel channel = MethodChannel(
    'plugins.flutter.io/integration_test',
  );
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    channel,
    (MethodCall call) async =>
        call.method == 'captureScreenshot' ? Uint8List(0) : null,
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      null,
    ),
  );
}

/// Pumps until [ready], failing with [what] after ten seconds of frames.
Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() ready,
  String what,
) async {
  for (int frame = 0; frame < 312 && !ready(); frame++) {
    await tester.pump(const Duration(milliseconds: 32));
  }
  if (!ready()) {
    throw TestFailure(
      'x312 frames: still waiting for $what. Reproduce: flutter drive '
      '--driver=test_driver/integration_test.dart '
      '--target=integration_test/x312_frames_test.dart',
    );
  }
}

/// True once a photo has been decoded and is on screen.
bool photoDrawn(WidgetTester tester) {
  final Finder raw = find.descendant(
    of: find.byKey(const Key('photo-avatar-image')),
    matching: find.byType(RawImage),
  );
  return tester.widgetList<RawImage>(raw).any((RawImage i) => i.image != null);
}

Widget app(Widget home, Locale locale) => MaterialApp(
  theme: buildAppTheme(),
  debugShowCheckedModeBanner: false,
  locale: locale,
  supportedLocales: appSupportedLocales,
  localizationsDelegates: const <LocalizationsDelegate<Object>>[
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  home: home,
);

void script(FakeAccountHttp http, bool ar) {
  final String karim = ar ? 'كريم' : 'Karim';
  final String layla = ar ? 'ليلى' : 'Layla';
  final String zozo = ar ? 'زوزو' : 'Zozo';
  http.setRoute(
    '/auth/google',
    200,
    jsonEncode(<String, Object?>{'name': layla, 'account_key': kKey}),
  );
  http.setRoute(
    '/account/league',
    200,
    jsonEncode(<String, Object?>{
      'week': '2026-W52',
      'ends_ms': 1798761600000,
      'seconds_left': 3 * 86400 + 3600,
      'league': 2,
      'players': 3,
      'rows': <Object?>[
        <String, Object?>{
          'rank': 1,
          'name': karim,
          'level': 4,
          'points': 340,
          'photo': kPhoto,
        },
        <String, Object?>{
          'rank': 2,
          'name': layla,
          'level': 3,
          'points': 120,
          'me': true,
        },
        <String, Object?>{'rank': 3, 'name': zozo, 'level': 2, 'points': 40},
      ],
      'me': <String, Object?>{'rank': 2, 'points': 120},
      'last_week': null,
    }),
  );
  http.setRoute(
    '/account/profile',
    200,
    jsonEncode(<String, Object?>{
      'name': layla,
      'friend_code': 'K7M2Q9XA',
      'level': 3,
      'points': 230,
      'next_level_points': 450,
      'wins': 4,
      'losses': 2,
      'games': 6,
      'history': <Object?>[],
    }),
  );
  http.setRoute(
    '/account/friends',
    200,
    jsonEncode(<String, Object?>{
      'friends': <Object?>[
        <String, Object?>{
          'id': '0123456789abcdef',
          'name': karim,
          'level': 4,
          'photo': kPhoto,
        },
        <String, Object?>{'id': '1123456789abcdef', 'name': zozo, 'level': 2},
      ],
    }),
  );
}

void main() {
  final IntegrationTestWidgetsFlutterBinding binding =
      IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  installOfflineSeams();

  for (final String lang in <String>['en', 'ar']) {
    testWidgets('x312 frames, $lang', (WidgetTester tester) async {
      final Locale locale = Locale(lang);
      stubScreenshotChannel(tester);
      await binding.convertFlutterSurfaceToImage();
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.clear();
      await hiddenPlayers.load();

      final Uint8List picture = await drawPicture();
      final HttpServer photos = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => photos.close(force: true));
      photos.listen((HttpRequest request) {
        if (request.uri.path == '/photo/$kPhoto.webp') {
          request.response.headers.contentType = ContentType('image', 'png');
          request.response.add(picture);
        } else {
          request.response.statusCode = 404;
        }
        request.response.close();
      });
      final FakeAccountHttp http = FakeAccountHttp();
      script(http, lang == 'ar');
      final AccountService account = AccountService(
        origin: Uri.parse('http://127.0.0.1:${photos.port}'),
        google: FakeGoogle(),
        http: http.call,
        keys: MemoryAccountKeyStore(),
      );
      await account.load();
      await account.signIn();
      final Directory dir = await Directory.systemTemp.createTemp('x312');
      addTearDown(() => dir.deleteSync(recursive: true));
      devicePhotoStore = DevicePhotoStore(directory: () async => dir);
      addTearDown(() => devicePhotoStore = DevicePhotoStore());

      Future<void> shoot(String step) async {
        // Real frames, so the surface has painted what was just checked.
        for (int frame = 0; frame < 30; frame++) {
          await tester.pump(const Duration(milliseconds: 32));
        }
        await binding.takeScreenshot('x312-$step-$lang');
      }

      Future<void> bring(Key key) async {
        await pumpUntil(
          tester,
          () => find.byKey(key).evaluate().isNotEmpty,
          '$key, $lang',
        );
        await tester.ensureVisible(find.byKey(key));
        await tester.pumpAndSettle();
      }

      Future<void> press(Key key) async {
        await bring(key);
        await tester.tap(find.byKey(key));
        await tester.pumpAndSettle();
      }

      /// Scrolls a lazy list until [key] is built.
      Future<void> scrollTo(Key list, Key key) async {
        await pumpUntil(
          tester,
          () => find.byKey(list).evaluate().isNotEmpty,
          '$list, $lang',
        );
        await tester.scrollUntilVisible(
          find.byKey(key),
          120,
          scrollable: find
              .descendant(
                of: find.byKey(list),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(app(LeagueScreen(account: account), locale));
      await tester.pumpAndSettle();
      await scrollTo(const Key('league-list'), const Key('league-row-3'));
      await bring(const Key('league-row-1'));
      await pumpUntil(tester, () => photoDrawn(tester), 'the row photo, $lang');
      await shoot('league');

      await press(const Key('league-row-1'));
      await bring(const Key('player-sheet'));
      await pumpUntil(tester, () => photoDrawn(tester), 'sheet photo, $lang');
      await shoot('league-sheet');

      await press(const Key('player-sheet-hide'));
      await bring(const Key('league-row-1'));
      expect(
        find.byKey(const Key('player-sheet')),
        findsNothing,
        reason: 'x312 frames, $lang: Hide closes the sheet',
      );
      await shoot('league-hidden');

      await press(const Key('league-row-1'));
      await bring(const Key('player-sheet-show'));
      await shoot('hidden-sheet');

      await press(const Key('player-sheet-show'));
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(app(ProfileScreen(account: account), locale));
      await tester.pumpAndSettle();
      const Key list = Key('profile-list');
      const Key friend = Key('profile-friend-open-1123456789abcdef');
      await scrollTo(list, friend);
      await bring(friend);
      await shoot('friends');

      await tester.scrollUntilVisible(
        find.byKey(const Key('profile-photo-change')),
        -120,
        scrollable: find
            .descendant(of: find.byKey(list), matching: find.byType(Scrollable))
            .first,
      );
      await press(const Key('profile-photo-change'));
      await bring(const Key('photo-rules-sheet'));
      await shoot('photo-rules');
    });
  }
}
