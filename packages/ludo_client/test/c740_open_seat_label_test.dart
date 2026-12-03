// Order 740t: the empty seat label is never cut at large text (X245),
// from the contract of order 740 (work/ludo/orders/740-x245-open-seat-label.md).
//
// Every open seat card in the lobby shows its whole label ("Waiting for a
// friend", or "Waiting for a player" in an open room) at text scales 1.0 to
// 2.0, widths 320, 360 and 411 dp, in en and ar, in 2-, 3- and 4-seat rooms
// with any mix of seated and open seats: wrapped as far as it needs, never
// ellipsized, never clipped, never overflowing. App strings in the seat area
// (the "You" tag, the origin label) are never ellipsized either.
//
// Real fonts (Ahem frames hid X212), a real RoomController over FakeTransport,
// the real LobbyScreen. There are no random inputs: a case is named by its
// test name and every failure carries that name, the frames pushed and the
// command that replays it:
//   cd packages/ludo_client && flutter test test/c740_open_seat_label_test.dart \
//     --plain-name '<test name>'

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/install_id.dart';
import 'package:ludo_client/src/lobby_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/net/transport.dart';
import 'package:ludo_client/src/seat_card.dart' show kSeatCardMinHeight;
import 'package:ludo_client/src/theme.dart' show buildAppTheme;
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';

const String _file = 'c740_open_seat_label_test.dart';
const String _code = 'K7M2QP';
const double _eps = 0.5;

/// The open seat card's height at text scale 1.0, 360x640, en, 2 seats, normal
/// room. Measured on the unchanged lib at 061c705 by this control case itself
/// (it printed "open card height 62.0dp" while kSeatCardMinHeight is 56): the
/// minimum plus the card's own padding and label line. A fix that inflates the
/// default layout moves this number.
const double _pinnedDefaultOpenCardHeight = 62;

int _idSeq = 0;
String _frame(String type, Map<String, Object?> data, {String? re}) {
  _idSeq += 1;
  return jsonEncode(<String, Object?>{
    'v': 1,
    't': type,
    'id': 'c740-srv-${_idSeq.toString().padLeft(6, '0')}',
    're': ?re,
    'd': data,
  });
}

Map<String, Object?> _decode(String text) =>
    jsonDecode(text) as Map<String, Object?>;

const List<String> _names = <String>['Sam', 'Bob', 'Cy', 'Dee'];

Map<String, Object?> _roomJson({
  required int players,
  required int seated,
  required bool open,
}) => <String, Object?>{
  'code': _code,
  'state': 'LOBBY',
  'host_seat': 0,
  'players': players,
  'rules': <String, Object?>{
    'blocks': true,
    'capture_bonus': true,
    'turn_seconds': 45,
  },
  'chain_commit': 'a' * 64,
  'chain_index': 0,
  'game_id': null,
  'client_seeds': null,
  'seats': <Map<String, Object?>>[
    for (int s = 0; s < seated; s++)
      <String, Object?>{
        'seat': s,
        'name': _names[s],
        'connected': true,
        'tokens': const <int>[-1, -1, -1, -1],
        'client_seed': null,
        'seed_origin': null,
        'via': s == 0 ? 'host' : 'link',
      },
  ],
  'turn': null,
  'winner': null,
  'seq': 1,
  'open': open,
  if (open) 'fill_ms': 0,
};

class _Silent implements FeedbackService {
  @override
  void play(FeedbackCue cue) {}
}

class _Connector {
  _Connector(this.transport);
  final FakeTransport transport;
  bool used = false;
  Future<WireTransport> call(Uri url) async {
    if (used) {
      throw StateError('c740 rig: a second connect was not expected');
    }
    used = true;
    return transport;
  }
}

Future<void> _loadAppFonts() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  final FontLoader poppins = FontLoader('Poppins');
  for (final String asset in const <String>[
    'fonts/Poppins-Regular.ttf',
    'fonts/Poppins-Medium.ttf',
    'fonts/Poppins-SemiBold.ttf',
    'fonts/Poppins-Bold.ttf',
  ]) {
    poppins.addFont(rootBundle.load(asset));
  }
  await poppins.load();
  final FontLoader arabic = FontLoader('Noto Sans Arabic');
  for (final String asset in const <String>[
    'fonts/NotoSansArabic-Regular.ttf',
    'fonts/NotoSansArabic-Bold.ttf',
  ]) {
    arabic.addFont(rootBundle.load(asset));
  }
  await arabic.load();
}

/// App strings seen in the seat area across the sweep: text -> cases seen in.
final Map<String, int> _coveredAppStrings = <String, int>{};

class _Case {
  _Case(
    this.tag,
    this.locale,
    this.scale,
    this.width,
    this.players,
    this.seated,
    this.open,
  );
  final String tag;
  final Locale locale;
  final double scale;
  final double width;
  final int players;
  final int seated;
  final bool open;

  int get openSeats => players - seated;

  String get name =>
      'X245 open seat label [$tag scale $scale w$width ${players}p '
      '${seated}seated ${open ? 'open' : 'normal'} room]';

  String get why =>
      'case "$name" (locale $tag, text scale $scale, width ${width}x640, '
      '$players seats of which $seated seated and $openSeats open, '
      '${open ? 'open room' : 'normal room'}). reproduce: cd '
      "packages/ludo_client && flock /tmp/ludo-suite.lock flutter test "
      "test/$_file --plain-name '$name'";
}

/// Builds the lobby for [c] as the host (seat 0) and returns the controller.
Future<RoomController> _pump(WidgetTester tester, _Case c) async {
  tester.view.devicePixelRatio = 3;
  tester.view.physicalSize = Size(c.width * 3, 640 * 3);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final FakeTransport transport = FakeTransport();
  final _Connector connector = _Connector(transport);
  final RoomController controller = RoomController(
    serverUrl: Uri.parse('wss://c740.invalid/ws'),
    connect: connector.call,
    autoReconnectDelays: const <Duration>[],
    clock: () => DateTime.utc(2026, 12, 4, 9),
  );
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      locale: c.locale,
      supportedLocales: appSupportedLocales,
      localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      builder: (BuildContext context, Widget? child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(c.scale)),
        child: child!,
      ),
      home: FeedbackScope(
        settings: FeedbackSettings.forTest(),
        service: _Silent(),
        child: LobbyScreen(
          controller: controller,
          action: LobbyAction.create,
          code: null,
          playerName: 'Sam',
          players: c.players,
          open: c.open,
        ),
      ),
    ),
  );
  await tester.pump();
  final String reqId = _decode(transport.sentRaw.last)['id']! as String;
  transport.pushText(
    _frame('seat_assigned', <String, Object?>{
      'seat': 0,
      'seat_token': 'tok-c740-001',
    }),
  );
  transport.pushText(
    _frame(
      'room',
      _roomJson(players: c.players, seated: c.seated, open: c.open),
      re: reqId,
    ),
  );
  await tester.pump();
  await tester.pump();
  expect(
    controller.phase,
    RoomPhase.connected,
    reason: 'fixture: expected a connected controller. ${c.why}',
  );
  await tester.pump(const Duration(milliseconds: 400));
  return controller;
}

bool _isOpenCardKey(Widget w) {
  final Key? k = w.key;
  return k is ValueKey<String> &&
      RegExp(r'^lobby-seat-open-\d+$').hasMatch(k.value);
}

void main() {
  late String install;
  setUpAll(_loadAppFonts);
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    install = await installId();
  });
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{
      kInstallIdKey: install,
    });
  });
  tearDownAll(() {
    final List<String> lines =
        _coveredAppStrings.entries
            .map((MapEntry<String, int> e) => '"${e.key}" x${e.value}')
            .toList()
          ..sort();
    // ignore: avoid_print
    print('c740 class sweep covered app strings: ${lines.join(', ')}');
  });

  const List<(String, Locale)> locales = <(String, Locale)>[
    ('en', Locale('en')),
    ('ar', Locale('ar')),
  ];
  const List<double> scales = <double>[1.0, 1.3, 1.6, 2.0];
  const List<double> widths = <double>[320, 360, 411];
  // (players, seated)
  const List<(int, int)> rooms = <(int, int)>[(2, 1), (3, 2), (4, 2), (4, 1)];

  // Control: the default layout is what it is today.
  testWidgets('X245 control: default open card height is unchanged [en]', (
    WidgetTester tester,
  ) async {
    final _Case c = _Case('en', const Locale('en'), 1.0, 360, 2, 1, false);
    await _pump(tester, c);
    final Finder any = find.byWidgetPredicate(_isOpenCardKey);
    expect(
      any,
      findsOneWidget,
      reason:
          'expected exactly one open seat card in a 2 seat room with the '
          'host seated; found ${any.evaluate().length}. ${c.why}',
    );
    final double h = tester.getSize(any).height;
    // ignore: avoid_print
    print(
      'c740 control: open card height ${h}dp, '
      'kSeatCardMinHeight $kSeatCardMinHeight',
    );
    expect(
      h,
      closeTo(_pinnedDefaultOpenCardHeight, _eps),
      reason:
          'expected the open card to be $_pinnedDefaultOpenCardHeight dp '
          'tall in the default layout (text scale 1.0, 360x640, en, 2 seats, '
          'normal room), measured $h. ${c.why}',
    );
    expect(tester.takeException(), isNull, reason: c.why);
  });

  for (final (String tag, Locale locale) in locales) {
    for (final double scale in scales) {
      for (final double width in widths) {
        for (final (int players, int seated) in rooms) {
          for (final bool open in <bool>[false, true]) {
            final _Case c = _Case(
              tag,
              locale,
              scale,
              width,
              players,
              seated,
              open,
            );
            testWidgets(c.name, (WidgetTester tester) async {
              await _pump(tester, c);
              final AppLocalizations loc = lookupAppLocalizations(locale);
              final String expected = open
                  ? loc.lobbyOpenSeatPlayer
                  : loc.lobbyOpenSeat;

              final Finder cards = find.byWidgetPredicate(_isOpenCardKey);
              expect(
                cards.evaluate().length,
                c.openSeats,
                reason:
                    'expected ${c.openSeats} open seat cards '
                    '(Key lobby-seat-open-<i>); found '
                    '${cards.evaluate().length}. ${c.why}',
              );

              for (final Element el in cards.evaluate()) {
                final Key key = el.widget.key!;
                final Finder card = find.byKey(key);
                final Rect cardRect = tester.getRect(card);

                // 1. the label is whole and not cut.
                final Finder label = find.descendant(
                  of: card,
                  matching: find.text(expected),
                );
                expect(
                  label,
                  findsOneWidget,
                  reason:
                      'expected one Text with exactly "$expected" inside '
                      '$key; found ${label.evaluate().length}. ${c.why}',
                );
                final RenderParagraph p = tester.renderObject<RenderParagraph>(
                  label,
                );
                expect(
                  p.text.toPlainText(),
                  expected,
                  reason:
                      'expected the label string "$expected" in $key. '
                      '${c.why}',
                );
                expect(
                  p.didExceedMaxLines,
                  isFalse,
                  reason:
                      'expected the label "$expected" in $key to show '
                      'whole, but the paragraph is cut (didExceedMaxLines '
                      'true, ${p.size.width.toStringAsFixed(1)}x'
                      '${p.size.height.toStringAsFixed(1)} dp, card '
                      '${cardRect.width.toStringAsFixed(1)}x'
                      '${cardRect.height.toStringAsFixed(1)} dp). ${c.why}',
                );

                // 2. the label lies inside its card, the card inside the
                //    screen horizontally.
                final Rect lr = tester.getRect(label);
                final bool inside =
                    lr.left >= cardRect.left - _eps &&
                    lr.right <= cardRect.right + _eps &&
                    lr.top >= cardRect.top - _eps &&
                    lr.bottom <= cardRect.bottom + _eps;
                expect(
                  inside,
                  isTrue,
                  reason:
                      'expected the label box $lr inside the card box '
                      '$cardRect of $key (eps $_eps). ${c.why}',
                );
                expect(
                  cardRect.left >= -_eps && cardRect.right <= c.width + _eps,
                  isTrue,
                  reason:
                      'expected $key $cardRect inside 0..${c.width} '
                      'horizontally. ${c.why}',
                );
              }

              // 5. class sweep: app strings in the seat area are not cut.
              final Set<String> nameSet = _names.toSet();
              final Finder seatCards = find.byWidgetPredicate((Widget w) {
                final Key? k = w.key;
                return k is ValueKey<String> &&
                    RegExp(r'^lobby-seat-(open-)?\d+$').hasMatch(k.value);
              });
              expect(
                seatCards.evaluate().length,
                c.players,
                reason:
                    'expected one card per seat (${c.players}) keyed '
                    'lobby-seat-<n> or lobby-seat-open-<i>; found '
                    '${seatCards.evaluate().length}. ${c.why}',
              );
              for (final Element card in seatCards.evaluate()) {
                final Finder texts = find.descendant(
                  of: find.byWidget(card.widget),
                  matching: find.byType(Text),
                );
                for (final Element te in texts.evaluate()) {
                  final Text t = te.widget as Text;
                  final String s = t.data ?? t.textSpan?.toPlainText() ?? '';
                  if (s.isEmpty || nameSet.contains(s)) {
                    continue;
                  }
                  final RenderObject? ro = te.renderObject;
                  if (ro is! RenderParagraph) {
                    continue;
                  }
                  _coveredAppStrings.update(
                    s,
                    (int n) => n + 1,
                    ifAbsent: () => 1,
                  );
                  expect(
                    ro.didExceedMaxLines,
                    isFalse,
                    reason:
                        'expected the app string "$s" in ${card.widget.key} '
                        'to be shown whole, but it is ellipsized or cut '
                        '(${ro.size.width.toStringAsFixed(1)}x'
                        '${ro.size.height.toStringAsFixed(1)} dp). ${c.why}',
                  );
                }
              }

              // 3. nothing threw, no RenderFlex overflow.
              final Object? ex = tester.takeException();
              expect(
                ex,
                isNull,
                reason:
                    'expected no exception or RenderFlex overflow; got '
                    '$ex. ${c.why}',
              );
            });
          }
        }
      }
    }
  }
}
