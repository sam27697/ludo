// The players this phone has been told to hide (docs/PROTOCOL.md section 53).
// Nothing is sent anywhere: a hidden player is only drawn differently here.
// A league row carries no player id, so a player is keyed on the photo id when
// there is one, and on the name otherwise. A player who changes their photo is
// seen again.

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// SharedPreferences string list; entries are `photo:<id>` or `name:<name>`.
const String kHiddenPlayersKey = 'hidden_players';

class HiddenPlayers extends ChangeNotifier {
  Set<String> _entries = <String>{};

  static String _entry(String name, String? photo) =>
      photo != null ? 'photo:$photo' : 'name:$name';

  /// Reads the store; safe to call again. A store that cannot be read is
  /// reported, and what was already known stays.
  Future<void> load() async {
    final Set<String> read;
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      read = <String>{...?prefs.getStringList(kHiddenPlayersKey)};
    } on Object catch (error, stack) {
      _report(error, stack, 'reading the hidden players');
      return;
    }
    if (!setEquals(read, _entries)) {
      _entries = read;
      notifyListeners();
    }
  }

  bool isHidden({required String name, String? photo}) =>
      _entries.contains(_entry(name, photo));

  /// Hides the player at once, then stores it.
  Future<void> hide({required String name, String? photo}) async {
    if (_entries.add(_entry(name, photo))) {
      notifyListeners();
      await _store();
    }
  }

  /// Shows the player again at once, then stores it.
  Future<void> show({required String name, String? photo}) async {
    if (_entries.remove(_entry(name, photo))) {
      notifyListeners();
      await _store();
    }
  }

  Future<void> _store() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final bool stored = await prefs.setStringList(
        kHiddenPlayersKey,
        _entries.toList(),
      );
      if (!stored) {
        throw StateError('the store refused the hidden players');
      }
    } on Object catch (error, stack) {
      _report(error, stack, 'storing the hidden players');
    }
  }

  void _report(Object error, StackTrace stack, String doing) {
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stack,
        library: 'hidden players',
        context: ErrorDescription(doing),
      ),
    );
  }
}

/// The app's one instance.
final HiddenPlayers hiddenPlayers = HiddenPlayers();
