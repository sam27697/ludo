// Order 741 (X219, doctrine P3 and P8): one fact, one wording.
//
// A room with no free seat is reported in two places: the lobby error line
// when the server answers ROOM_FULL, and the knock outcome on Home. Both
// must say the same words. Lobby error lines are sentences and end with a
// full stop; knock outcomes are titles and carry none. That is the only
// difference allowed.
//
// Reproduce:
//   cd packages/ludo_client
//   flutter test test/c741_room_full_one_wording_test.dart

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/lobby_screen.dart';

const String _repro =
    'Reproduce: cd packages/ludo_client && '
    'flutter test test/c741_room_full_one_wording_test.dart';

String _withoutFinalStop(String s) {
  final String t = s.trimRight();
  return t.endsWith('.') ? t.substring(0, t.length - 1) : t;
}

void main() {
  for (final String lang in <String>['en', 'ar']) {
    final AppLocalizations loc = lookupAppLocalizations(Locale(lang));

    group('X219 room full, $lang', () {
      test('the lobby ROOM_FULL line says what the Home knock outcome says', () {
        final String lobby = lobbyErrorMessage(loc, 'ROOM_FULL');
        expect(
          _withoutFinalStop(lobby),
          loc.knockOutcomeFull,
          reason:
              '$lang: lobby ROOM_FULL reads "$lobby", Home knock outcome reads '
              '"${loc.knockOutcomeFull}". One fact, one wording (X219). $_repro',
        );
      });

      test('the lobby line is a sentence: it ends with one full stop', () {
        final String lobby = lobbyErrorMessage(loc, 'ROOM_FULL');
        expect(
          lobby.endsWith('.') && !lobby.endsWith('..'),
          isTrue,
          reason:
              '$lang: lobby error lines end with a full stop like their '
              'neighbours; got "$lobby". $_repro',
        );
      });

      test('the Home outcome is a title: no final full stop', () {
        expect(
          loc.knockOutcomeFull.endsWith('.'),
          isFalse,
          reason:
              '$lang: knock outcomes are titles without a full stop; got '
              '"${loc.knockOutcomeFull}". $_repro',
        );
      });
    });
  }

  // The wording the master chose for this order. A later wording change
  // updates these two lines on purpose, in its own order.
  test('the chosen wording, en and ar', () {
    expect(
      lookupAppLocalizations(const Locale('en')).knockOutcomeFull,
      'This room is full',
      reason: 'en wording chosen in order 741. $_repro',
    );
    expect(
      lookupAppLocalizations(const Locale('ar')).knockOutcomeFull,
      'الغرفة ممتلئة',
      reason: 'ar wording chosen in order 741 (as pinned by 735p). $_repro',
    );
  });
}
