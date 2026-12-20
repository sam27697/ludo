// Name plate, join divider and code slot for C-278.
//
// The name plate has since left home: the name shows on the chip at the top
// (avatar initial or Icons.person, the pencil), and the field, with its hint,
// fill and label, is in the rename dialog the chip opens.
//
// Order 701 removed the join divider and moved the code slot and Join into
// the join sheet's code entry: the divider cases now pin its absence, and
// every code-slot case opens the code entry (a name first, X226).
//
// HomeScreen is mounted the way test/home_rule_toggles_test.dart mounts it
// when a case does not need a live socket: HomeScreen inside MaterialApp,
// with a controllerFactory whose connect throws. One mount per case.
//
// The divider copy is a literal. homeJoinDivider is not a getter on this
// base, so the test does not read it from AppLocalizations.

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart'
    show appSupportedLocales, buildAppTheme;
import 'package:ludo_client/src/home_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/session_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/home_flow.dart';

const Key _nameKey = Key('home-name-field');
const Key _codeKey = Key('room-code-field');
// Create a room sits behind Play with friends; Random game is the filled
// primary button.
const Key _friendsKey = Key('home-friends-button');
const Key _randomKey = Key('home-random-button');
const Key _joinKey = Key('join-room-button');
const Key _rejoinKey = Key('home-rejoin-button');
const Key _dividerKey = Key('home-join-divider');

const String _dividerEn = 'or join with a code';
const String _dividerAr = 'أو فوت بكود';

const String _nameEn = 'Your name';
const String _nameAr = 'اسمك';
const String _codeLabelEn = 'Room code';

const Size _phone = Size(360, 800);

const String _rejoinCode = 'K7M2QP';
const int _rejoinSeat = 2;
const String _rejoinToken = 'tok-rejoin-seed-001';

RoomController _throwingFactory() {
  return RoomController(
    serverUrl: Uri.parse('wss://home-name-join-test.invalid/ws'),
    connect: (Uri url) async {
      throw StateError(
        'home_name_join_test: this connector must not be asked to open '
        'a transport',
      );
    },
  );
}

Widget _homeApp({Locale? locale, double textScale = 1.0}) {
  return MaterialApp(
    theme: buildAppTheme(),
    locale: locale,
    supportedLocales: appSupportedLocales,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: Builder(
      builder: (BuildContext context) {
        return MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: HomeScreen(
            onToggleLocale: () {},
            controllerFactory: _throwingFactory,
          ),
        );
      },
    ),
  );
}

Future<void> _pumpHome(
  WidgetTester tester, {
  Locale? locale,
  Size? size,
  double textScale = 1.0,
}) async {
  if (size != null) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }
  await tester.pumpWidget(_homeApp(locale: locale, textScale: textScale));
  await tester.pumpAndSettle();
}

AppLocalizations _loc(WidgetTester tester) {
  return AppLocalizations.of(tester.element(find.byType(HomeScreen)));
}

Finder _iconIn(Key key, IconData icon) {
  return find.descendant(of: find.byKey(key), matching: find.byIcon(icon));
}

Finder _textIn(Key key, String text) {
  return find.descendant(of: find.byKey(key), matching: find.text(text));
}

TextField _field(WidgetTester tester, Key key) {
  final Finder finder = find.byKey(key);
  expect(finder, findsOneWidget, reason: 'fixture: $key must be on screen');
  return tester.widget<TextField>(finder);
}

void _expectNamePlate(WidgetTester tester, String hint) {
  final InputDecoration? decoration = _field(tester, _nameKey).decoration;
  final List<String> problems = <String>[];
  if (decoration?.labelText != null) {
    problems.add('labelText is "${decoration?.labelText}", expected null');
  }
  if (decoration?.hintText != hint) {
    problems.add('hintText is "${decoration?.hintText}", expected "$hint"');
  }
  if (decoration?.filled != true) {
    problems.add('filled is ${decoration?.filled}, expected true');
  }
  expect(
    problems,
    isEmpty,
    reason: 'name plate ($hint): ${problems.join('; ')}',
  );
}

/// Order 701: home-join-divider is removed from home, and its copy is
/// painted nowhere.
void _expectNoDivider(WidgetTester tester, String text) {
  expect(
    find.byKey(_dividerKey, skipOffstage: false),
    findsNothing,
    reason: 'order 701: home-join-divider must be gone from home',
  );
  expect(
    find.text(text, skipOffstage: false),
    findsNothing,
    reason: 'order 701: the divider copy "$text" must be painted nowhere',
  );
  expect(
    find.byKey(_codeKey, skipOffstage: false),
    findsNothing,
    reason: 'order 701: room-code-field must be gone from home',
  );
}

/// Order 701: a name, then the join sheet's code entry.
Future<void> _openEntry(WidgetTester tester) async {
  await enterOldDefaultName(tester);
  await openCodeEntry(tester);
}

/// C-447 D7: a seat record as v1.18.0 and older wrote it, `session.seat`
/// alone with no `session.seatSavedAt`. recordSeat now stamps a saved time,
/// and Home resumes a fresh record on its own; this file asserts about the
/// button, which a record with no saved time keeps.
Future<void> _recordLegacySeat(SeatRecord record) async {
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  await prefs.setStringList('session.seat', <String>[
    record.code,
    record.seat.toString(),
    record.seatToken,
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('en: name plate has no floating label, hints "Your name", '
      'and is filled', (WidgetTester tester) async {
    await _pumpHome(tester);

    final AppLocalizations loc = _loc(tester);
    expect(loc.localeName, 'en', reason: 'fixture: this case is English');
    expect(
      loc.homeNameFieldLabel,
      _nameEn,
      reason: 'fixture: homeNameFieldLabel must be "$_nameEn"',
    );
    await openNameDialog(tester);
    _expectNamePlate(tester, loc.homeNameFieldLabel);
  });

  testWidgets('ar: name plate has no floating label, hints "اسمك", '
      'and is filled', (WidgetTester tester) async {
    await _pumpHome(tester, locale: const Locale('ar'));

    final AppLocalizations loc = _loc(tester);
    expect(loc.localeName, 'ar', reason: 'fixture: this case is Arabic');
    expect(
      loc.homeNameFieldLabel,
      _nameAr,
      reason: 'fixture: homeNameFieldLabel must be "$_nameAr"',
    );
    await openNameDialog(tester);
    _expectNamePlate(tester, loc.homeNameFieldLabel);
  });

  testWidgets('saving dee shows D on the name chip', (
    WidgetTester tester,
  ) async {
    await _pumpHome(tester);

    await enterName(tester, 'dee');
    await tester.pump();

    expect(
      _textIn(homeNameChipKey, 'D'),
      findsOneWidget,
      reason: 'the name chip avatar must show "D" after saving "dee"',
    );
    expect(
      _iconIn(homeNameChipKey, Icons.person),
      findsNothing,
      reason: 'Icons.person must leave the name chip once a name is saved',
    );
  });

  testWidgets('with no name the chip shows Icons.person and no initial', (
    WidgetTester tester,
  ) async {
    // The rename dialog refuses an empty name (homeNameRequired), so a saved
    // name cannot be cleared; the empty state is a first launch.
    await _pumpHome(tester);

    expect(
      _iconIn(homeNameChipKey, Icons.person),
      findsOneWidget,
      reason: 'a chip with no name must show Icons.person',
    );
    expect(
      _textIn(homeNameChipKey, 'D'),
      findsNothing,
      reason: 'no avatar initial may show with no name',
    );
  });

  testWidgets('name chip shows Icons.edit_outlined', (
    WidgetTester tester,
  ) async {
    await _pumpHome(tester);

    expect(
      _iconIn(homeNameChipKey, Icons.edit_outlined),
      findsOneWidget,
      reason: 'home-name-chip must contain Icons.edit_outlined',
    );
  });

  testWidgets('name plate has a Semantics ancestor labelled "Your name"', (
    WidgetTester tester,
  ) async {
    await _pumpHome(tester);

    final AppLocalizations loc = _loc(tester);
    expect(loc.localeName, 'en', reason: 'fixture: this case is English');
    expect(
      loc.homeNameFieldLabel,
      _nameEn,
      reason: 'fixture: homeNameFieldLabel must be "$_nameEn"',
    );
    await openNameDialog(tester);
    expect(
      find.ancestor(
        of: find.byKey(_nameKey),
        matching: find.byWidgetPredicate(
          (Widget widget) =>
              widget is Semantics && widget.properties.label == _nameEn,
        ),
      ),
      findsOneWidget,
      reason:
          'home-name-field must have a Semantics ancestor labelled '
          '"$_nameEn"',
    );
  });

  testWidgets(
    'en: home-join-divider ("or join with a code") is gone from home',
    (WidgetTester tester) async {
      await _pumpHome(tester);
      expect(
        _loc(tester).localeName,
        'en',
        reason: 'fixture: this case is English',
      );
      _expectNoDivider(tester, _dividerEn);
    },
  );

  testWidgets('ar: home-join-divider ("أو فوت بكود") is gone from home', (
    WidgetTester tester,
  ) async {
    await _pumpHome(tester, locale: const Locale('ar'));
    expect(
      _loc(tester).localeName,
      'ar',
      reason: 'fixture: this case is Arabic',
    );
    _expectNoDivider(tester, _dividerAr);
  });

  testWidgets(
    'code slot has no floating label, hints "Room code", has no helper '
    'line (C-523 D3), and shows Icons.tag',
    (WidgetTester tester) async {
      await _pumpHome(tester);

      final AppLocalizations loc = _loc(tester);
      expect(loc.localeName, 'en', reason: 'fixture: this case is English');
      expect(
        loc.homeRoomCodeFieldLabel,
        _codeLabelEn,
        reason: 'fixture: homeRoomCodeFieldLabel must be "$_codeLabelEn"',
      );

      await _openEntry(tester);
      final InputDecoration? decoration = _field(tester, _codeKey).decoration;
      final List<String> problems = <String>[];
      if (decoration?.labelText != null) {
        problems.add('labelText is "${decoration?.labelText}", expected null');
      }
      if (decoration?.hintText != loc.homeRoomCodeFieldLabel) {
        problems.add(
          'hintText is "${decoration?.hintText}", expected '
          '"${loc.homeRoomCodeFieldLabel}"',
        );
      }
      if (decoration?.helperText != null) {
        problems.add(
          'helperText is "${decoration?.helperText}", expected null',
        );
      }
      if (_iconIn(_codeKey, Icons.tag).evaluate().isEmpty) {
        problems.add('Icons.tag is not inside room-code-field');
      }
      expect(problems, isEmpty, reason: 'code slot: ${problems.join('; ')}');
    },
  );

  testWidgets(
    'control: typing k7m2#0 and tapping Join still sets homeRoomCodeInvalid',
    (WidgetTester tester) async {
      await _pumpHome(tester);

      // A full-length code that fails isValidRoomCode: Join is in the tree
      // for it (C-523 D3), and a shorter one would have no Join to tap.
      await _openEntry(tester);
      await tester.enterText(find.byKey(_codeKey), 'k7m2#0');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.byKey(_joinKey));
      await tester.pump();

      expect(
        _field(tester, _codeKey).decoration?.errorText,
        _loc(tester).homeRoomCodeInvalid,
        reason:
            'an invalid code k7m2#0 must still set errorText to '
            'homeRoomCodeInvalid',
      );
    },
  );

  testWidgets('Create a room in the friends sheet contains Icons.add_rounded', (
    WidgetTester tester,
  ) async {
    await _pumpHome(tester);
    await enterOldDefaultName(tester);
    await tester.ensureVisible(find.byKey(_friendsKey));
    await tester.tap(find.byKey(_friendsKey));
    await tester.pump();
    await pumpUntilAtRest(
      tester,
      find.byKey(friendsCreateTileKey),
      what: 'friends-create-tile',
    );

    expect(
      _iconIn(friendsCreateTileKey, Icons.add_rounded),
      findsOneWidget,
      reason: 'friends-create-tile must contain Icons.add_rounded',
    );
  });

  testWidgets('join-room-button contains Icons.login_rounded', (
    WidgetTester tester,
  ) async {
    await _pumpHome(tester);
    // Join is in the tree only with a full-length code (C-523 D3).
    await _openEntry(tester);
    await tester.enterText(find.byKey(_codeKey), 'K7M2QP');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(
      _iconIn(_joinKey, Icons.login_rounded),
      findsOneWidget,
      reason: 'join-room-button must contain Icons.login_rounded',
    );
  });

  testWidgets(
    'a stored seat shows Icons.play_arrow_rounded on home-rejoin-button',
    (WidgetTester tester) async {
      await _recordLegacySeat(
        const SeatRecord(
          code: _rejoinCode,
          seat: _rejoinSeat,
          seatToken: _rejoinToken,
        ),
      );
      await _pumpHome(tester);

      expect(
        find.byKey(_rejoinKey),
        findsOneWidget,
        reason:
            'fixture: a stored record for "$_rejoinCode" must show '
            'home-rejoin-button',
      );
      expect(
        _iconIn(_rejoinKey, Icons.play_arrow_rounded),
        findsOneWidget,
        reason: 'home-rejoin-button must contain Icons.play_arrow_rounded',
      );
    },
  );

  testWidgets(
    'control: an empty code keeps elevated Random game and no Join, and a '
    'valid code brings Join in elevated (order 701: in the code entry, while '
    'the primary play button on home stays filled)',
    (WidgetTester tester) async {
      await _pumpHome(tester);
      await _openEntry(tester);

      expect(
        tester.widget<TextField>(find.byKey(_codeKey)).controller?.text,
        '',
        reason: 'fixture: room-code-field must start empty',
      );
      expect(
        tester.widget(find.byKey(_randomKey)),
        isA<ElevatedButton>(),
        reason:
            'home-random-button must be an ElevatedButton while the code '
            'is empty; found '
            '${tester.widget(find.byKey(_randomKey)).runtimeType}',
      );
      expect(
        find.byKey(_joinKey, skipOffstage: false),
        findsNothing,
        reason:
            'join-room-button must be absent while the code is empty '
            '(C-523 D3)',
      );

      await tester.enterText(find.byKey(_codeKey), 'AB23CD');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(
        tester.widget<TextField>(find.byKey(_codeKey)).controller?.text,
        'AB23CD',
      );
      expect(
        tester.widget(find.byKey(_joinKey)),
        isA<ElevatedButton>(),
        reason:
            'join-room-button must be an ElevatedButton once the code '
            'is valid; found '
            '${tester.widget(find.byKey(_joinKey)).runtimeType}',
      );
      // Order 701: home's primary button stays filled whatever the sheet
      // holds; the old swap to outlined is gone with the code field.
      expect(
        tester.widget(find.byKey(_randomKey)),
        isA<ElevatedButton>(),
        reason:
            'home-random-button stays an ElevatedButton on home; found '
            '${tester.widget(find.byKey(_randomKey)).runtimeType}',
      );
    },
  );

  testWidgets(
    'ar text scale 1.3 at 360 x 800: the code error is inside the view '
    'width and nothing throws',
    (WidgetTester tester) async {
      await _pumpHome(
        tester,
        locale: const Locale('ar'),
        size: _phone,
        textScale: 1.3,
      );

      // Full length, so Join is in the tree to tap (C-523 D3).
      await _openEntry(tester);
      await tester.enterText(find.byKey(_codeKey), 'k7m2#0');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.ensureVisible(find.byKey(_joinKey));
      await tester.tap(find.byKey(_joinKey));
      await tester.pump();

      expect(
        tester.takeException(),
        isNull,
        reason:
            'ar text scale 1.3 at $_phone must not throw while the code '
            'error is showing',
      );

      final String errorText = _loc(tester).homeRoomCodeInvalid;
      final Finder error = find.text(errorText);
      expect(
        error,
        findsOneWidget,
        reason: 'the code error must be showing ("$errorText")',
      );

      final double viewWidth =
          tester.view.physicalSize.width / tester.view.devicePixelRatio;
      final Rect rect = tester.getRect(error);
      expect(
        rect.left,
        greaterThanOrEqualTo(0),
        reason:
            'the code error must start inside the view width $viewWidth; '
            'rect left ${rect.left} top ${rect.top} right ${rect.right} '
            'bottom ${rect.bottom}',
      );
      expect(
        rect.right,
        lessThanOrEqualTo(viewWidth),
        reason:
            'the code error must end inside the view width $viewWidth; '
            'rect left ${rect.left} top ${rect.top} right ${rect.right} '
            'bottom ${rect.bottom}',
      );
    },
  );
}
