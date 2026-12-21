// Order X308e: the home name chip shows the signed-in player's level in the
// level frame of level_frame.dart, read from the profile the server already
// serves (docs/PROTOCOL.md section 44.4). A guest sees the chip as before; a
// level not read yet, or a read that failed, shows no level at all.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/account.dart';
import 'package:ludo_client/src/account_key_store.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/home_screen.dart';
import 'package:ludo_client/src/level_frame.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _key = 'KEY-x308e-home-chip-0123456789abcdefghij';
const Key _chip = Key('home-name-chip');
const Key _chipSemantics = Key('home-name-chip-semantics');
const Key _frame = Key('home-name-chip-level');
const Key _badge = Key('level-frame-badge');
const Key _chipText = Key('home-name-chip-text');

/// A server that answers config, sign-in and profile. While [gate] is set,
/// the profile waits on it (a level not read yet).
class _Server {
  _Server({this.level = 7, this.withKey = true});

  int level;
  bool withKey;
  int profileStatus = 200;
  Completer<void>? gate;
  final List<String> paths = <String>[];

  Future<({int status, String body})> call(
    String method,
    Uri url, {
    String? jsonBody,
    String? bearer,
  }) async {
    paths.add(url.path);
    switch (url.path) {
      case '/auth/config':
        return (
          status: 200,
          body: jsonEncode(<String, Object?>{'google_client_id': 'web-id'}),
        );
      case '/auth/google':
        return (
          status: 200,
          body: jsonEncode(<String, Object?>{
            'name': 'Layla',
            if (withKey) 'account_key': _key,
          }),
        );
      case '/account/profile':
        final Completer<void>? g = gate;
        if (g != null) {
          await g.future;
        }
        if (profileStatus != 200) {
          return (
            status: profileStatus,
            body: jsonEncode(<String, Object?>{'code': 'INTERNAL'}),
          );
        }
        return (
          status: 200,
          body: jsonEncode(<String, Object?>{
            'name': 'Layla',
            'friend_code': 'K7M2Q9XA',
            'level': level,
            'points': 50 * (level - 1) * (level - 1),
            'next_level_points': 50 * level * level,
            'wins': 3,
            'losses': 1,
            'games': 4,
            'history': <Object?>[],
          }),
        );
      default:
        return (status: 404, body: '{"code":"NOT_FOUND"}');
    }
  }
}

class _Google implements GoogleIdTokenSource {
  @override
  Future<String?> idToken(String serverClientId) async => 'tok';

  @override
  Future<void> signOut() async {}
}

RoomController _noController() =>
    throw StateError('no room is opened in this test');

Future<AccountService> _mount(
  WidgetTester tester,
  _Server server, {
  bool signIn = true,
  Locale locale = const Locale('en'),
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{
    'session.lastName': 'Layla',
  });
  tester.view.physicalSize = const Size(360, 640);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final AccountService service = AccountService(
    origin: Uri.parse('https://x308e.invalid'),
    google: _Google(),
    http: server.call,
    keys: MemoryAccountKeyStore(),
  );
  await tester.runAsync(() async {
    await service.load();
    if (signIn) {
      await service.signIn();
    }
  });
  debugAccountServiceOverride = service;
  addTearDown(() => debugAccountServiceOverride = null);
  await tester.pumpWidget(
    MaterialApp(
      locale: locale,
      supportedLocales: appSupportedLocales,
      localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: HomeScreen(onToggleLocale: () {}, controllerFactory: _noController),
    ),
  );
  await _settle(tester);
  return service;
}

Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 20; i += 1) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

String _label(WidgetTester tester) =>
    tester.widget<Semantics>(find.byKey(_chipSemantics)).properties.label ?? '';

String _badgeText(WidgetTester tester) => tester
    .widget<Text>(
      find.descendant(of: find.byKey(_badge), matching: find.byType(Text)),
    )
    .data!;

void main() {
  testWidgets('signed in: the frame, the number and the label, in English', (
    WidgetTester tester,
  ) async {
    final _Server server = _Server();
    await _mount(tester, server);
    expect(
      server.paths.where((String p) => p == '/account/profile'),
      hasLength(1),
    );
    expect(
      find.descendant(of: find.byKey(_chip), matching: find.byKey(_frame)),
      findsOneWidget,
    );
    final LevelAvatarFrame frame = tester.widget<LevelAvatarFrame>(
      find.byKey(_frame),
    );
    expect(frame.level, 7);
    expect(frame.excludeSemantics, isTrue);
    expect(_badgeText(tester), '7');
    expect(_label(tester), 'Your name: Layla, level 7. Tap to change it.');
    expect(
      find.bySemanticsLabel('Your name: Layla, level 7. Tap to change it.'),
      findsOneWidget,
    );
    // The chip keeps its height: the framed avatar is no taller than 48.
    expect(tester.getSize(find.byKey(_frame)).height, lessThanOrEqualTo(48));
  });

  testWidgets('signed in: Arabic label and the frame at the start (right)', (
    WidgetTester tester,
  ) async {
    final _Server server = _Server(level: 12);
    await _mount(tester, server, locale: const Locale('ar'));
    expect(find.byKey(_frame), findsOneWidget);
    expect(_badgeText(tester), '12');
    expect(_label(tester), 'اسمك: Layla، المستوى 12. اكبس لتغيّرو.');
    final double frameX = tester.getCenter(find.byKey(_frame)).dx;
    final double nameX = tester.getCenter(find.byKey(_chipText)).dx;
    expect(
      frameX,
      greaterThan(nameX),
      reason: 'RTL puts the avatar at the right',
    );
  });

  testWidgets('a guest sees no level, exactly as before', (
    WidgetTester tester,
  ) async {
    final _Server server = _Server();
    await _mount(tester, server, signIn: false);
    expect(find.byKey(_frame), findsNothing);
    expect(find.byType(LevelAvatarFrame), findsNothing);
    expect(_label(tester), 'Your name: Layla. Tap to change it.');
    expect(server.paths.where((String p) => p == '/account/profile'), isEmpty);
  });

  testWidgets('a guest in Arabic sees no level', (WidgetTester tester) async {
    await _mount(tester, _Server(), signIn: false, locale: const Locale('ar'));
    expect(find.byKey(_frame), findsNothing);
    expect(_label(tester), 'اسمك: Layla. اكبس لتغيّرو.');
  });

  testWidgets('not loaded yet: no frame and no number until the answer', (
    WidgetTester tester,
  ) async {
    final _Server server = _Server()..gate = Completer<void>();
    await _mount(tester, server);
    expect(find.byKey(_frame), findsNothing);
    expect(find.byKey(_badge), findsNothing);
    expect(_label(tester), 'Your name: Layla. Tap to change it.');
    server.gate!.complete();
    await _settle(tester);
    expect(find.byKey(_frame), findsOneWidget);
    expect(_label(tester), 'Your name: Layla, level 7. Tap to change it.');
  });

  testWidgets('a failed read shows no level', (WidgetTester tester) async {
    final _Server server = _Server()..profileStatus = 500;
    await _mount(tester, server);
    expect(find.byKey(_frame), findsNothing);
    expect(_label(tester), 'Your name: Layla. Tap to change it.');
  });

  testWidgets('signed in without an account key: no read, no level', (
    WidgetTester tester,
  ) async {
    final _Server server = _Server(withKey: false);
    await _mount(tester, server);
    expect(find.byKey(_frame), findsNothing);
    expect(server.paths.where((String p) => p == '/account/profile'), isEmpty);
  });

  testWidgets('signing out takes the level away', (WidgetTester tester) async {
    final _Server server = _Server();
    final AccountService service = await _mount(tester, server);
    expect(find.byKey(_frame), findsOneWidget);
    await tester.runAsync(service.signOut);
    await _settle(tester);
    expect(find.byKey(_frame), findsNothing);
    expect(_label(tester), 'Your name: Layla. Tap to change it.');
  });
}
