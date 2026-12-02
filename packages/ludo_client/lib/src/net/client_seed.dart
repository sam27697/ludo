import 'dart:math';

/// The alphabet docs/PROTOCOL.md section 11 allows for a client seed:
/// `[A-Za-z0-9_-]`.
const String _seedAlphabet =
    'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-';

/// Characters in one client seed. The wire accepts 1 to 64 (section 11).
const int clientSeedLength = 32;

final Random _secureRandom = Random.secure();

/// A fresh client seed for `set_seed`: [clientSeedLength] characters drawn
/// from `[A-Za-z0-9_-]` with [Random.secure]. It is never derived from the
/// install id, the seat token, the clock or any earlier seed, so the entropy
/// this phone adds to the room's dice is its own (docs/PROTOCOL.md section 11,
/// docs/FAIRNESS.md). Every call returns a new value.
String newClientSeed() {
  final StringBuffer out = StringBuffer();
  for (int i = 0; i < clientSeedLength; i++) {
    out.write(_seedAlphabet[_secureRandom.nextInt(_seedAlphabet.length)]);
  }
  return out.toString();
}
