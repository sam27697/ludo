// Every test starts with an answering preferences store in which the player
// rules are accepted (docs/PROTOCOL.md section 59), so a test that types a
// name or a message is not about the rules unless it says so. Without a store
// the read never completes under flutter_test. A file that seeds its own
// values does it after this and wins.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'player_rules_agreed': true,
    });
  });
  await testMain();
}
