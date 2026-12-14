// Where the account key of docs/PROTOCOL.md section 44.1 is kept on the
// device. The key is a bearer credential for the player's game record and
// friend list, so it lives in the platform's secure store (the Android
// Keystore on Android), never in SharedPreferences, a log line or a backup.
// The Google ID token is never kept anywhere; only this key is.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Reads, writes and forgets the one account key.
abstract class AccountKeyStore {
  /// The stored key, or null when there is none or it cannot be read.
  Future<String?> read();

  Future<void> write(String key);

  Future<void> clear();
}

/// The name the key is stored under. Nothing else is stored by this class.
const String kAccountKeyStoreName = 'account.key';

/// The real store, over flutter_secure_storage.
///
/// A store that cannot be reached is not an error the player has to see: the
/// key then lives in memory for this run only, and the next run asks the
/// player to sign in again before it shows the record. A missing platform
/// plugin (a widget test, a desktop build) is that case and is quiet; any
/// other failure is reported.
class SecureAccountKeyStore implements AccountKeyStore {
  const SecureAccountKeyStore([this._storage = const FlutterSecureStorage()]);

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read() async {
    try {
      final String? value = await _storage.read(key: kAccountKeyStoreName);
      return value == null || value.isEmpty ? null : value;
    } on Object catch (error, stack) {
      _report(error, stack, 'reading the account key');
      return null;
    }
  }

  @override
  Future<void> write(String key) async {
    try {
      await _storage.write(key: kAccountKeyStoreName, value: key);
    } on Object catch (error, stack) {
      _report(error, stack, 'writing the account key');
    }
  }

  @override
  Future<void> clear() async {
    try {
      await _storage.delete(key: kAccountKeyStoreName);
    } on Object catch (error, stack) {
      _report(error, stack, 'clearing the account key');
    }
  }

  void _report(Object error, StackTrace stack, String context) {
    if (error is MissingPluginException) {
      return;
    }
    // The error names the operation only; the key itself is never in it.
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stack,
        library: 'account key store',
        context: ErrorDescription(context),
      ),
    );
  }
}

/// A store in memory, for tests and for a device without a secure store.
class MemoryAccountKeyStore implements AccountKeyStore {
  MemoryAccountKeyStore([this.value]);

  String? value;
  int writes = 0;
  int clears = 0;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String key) async {
    writes += 1;
    value = key;
  }

  @override
  Future<void> clear() async {
    clears += 1;
    value = null;
  }
}
