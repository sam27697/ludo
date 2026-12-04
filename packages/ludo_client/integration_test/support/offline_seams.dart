// Seams every integration test entry installs first, so a booted app never
// reaches a production URL (order 745).
import 'package:ludo_client/src/app_floor.dart';

/// Answers the update floor locally: no floor learned, nothing gated.
void installOfflineSeams() {
  appFloorFetcherOverride = () async => null;
}
