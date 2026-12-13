// docs/PROTOCOL.md section 44.3.4: friend refs. A ref is an opaque one-use
// string, base64url of 16 CSPRNG bytes, valid for 24 hours and only for the
// account it was handed to. It names the account to add without revealing
// that account's friend code or hash. Refs live in memory only; a restart
// forgets them, which costs a player nothing but the button on an old end
// card.

import 'dart:convert';
import 'dart:math';

import 'clock.dart';

/// Section 44.3.4: how long a ref stays good.
const Duration friendRefLifetime = Duration(hours: 24);

final RegExp _refPattern = RegExp(r'^[A-Za-z0-9_-]{22}$');

class FriendRefs {
  FriendRefs({required Clock clock, Random? random})
      : _clock = clock,
        _random = random ?? Random.secure();

  final Clock _clock;
  final Random _random;
  final Map<String, _Ref> _refs = <String, _Ref>{};

  /// A new ref that lets the account [viewer] add the account [target].
  String mint(String viewer, String target) {
    while (true) {
      final List<int> bytes = List<int>.generate(
        16,
        (_) => _random.nextInt(256),
        growable: false,
      );
      final String ref = base64Url.encode(bytes).replaceAll('=', '');
      if (_refs.containsKey(ref)) {
        continue;
      }
      _refs[ref] = _Ref(
        viewer: viewer,
        target: target,
        expires: _clock.now.add(friendRefLifetime),
      );
      return ref;
    }
  }

  /// The account [ref] names for [viewer], or null when the ref is malformed,
  /// unknown, used, expired or was handed to another account. Does not spend
  /// it; [spend] does.
  String? targetFor(String ref, String viewer) {
    if (!_refPattern.hasMatch(ref)) {
      return null;
    }
    final _Ref? found = _refs[ref];
    if (found == null) {
      return null;
    }
    if (!_clock.now.isBefore(found.expires)) {
      _refs.remove(ref);
      return null;
    }
    if (found.viewer != viewer) {
      return null;
    }
    return found.target;
  }

  /// Spends [ref]: no later call finds it.
  void spend(String ref) {
    _refs.remove(ref);
  }

  /// Drops every ref handed to or naming [account], for an account that was
  /// deleted.
  void forget(String account) {
    _refs.removeWhere(
      (String _, _Ref r) => r.viewer == account || r.target == account,
    );
  }

  /// Drops every expired ref. Run by the housekeeping sweep.
  void prune() {
    final DateTime now = _clock.now;
    _refs.removeWhere((String _, _Ref r) => !now.isBefore(r.expires));
  }

  /// How many refs are held, for tests.
  int get length => _refs.length;
}

class _Ref {
  _Ref({required this.viewer, required this.target, required this.expires});

  final String viewer;
  final String target;
  final DateTime expires;
}
