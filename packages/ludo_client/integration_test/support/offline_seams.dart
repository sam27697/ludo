// Seams every integration test entry installs first, so a booted app never
// reaches a production URL (order 745, order 782).
import 'package:ludo_client/src/app_floor.dart';
import 'package:ludo_client/src/app_notice.dart';

/// Answers the update floor and the app notice locally: no floor learned,
/// nothing gated, every switch at its default.
void installOfflineSeams() {
  appFloorFetcherOverride = () async => null;
  appNoticeFetcherOverride = () async => AppNotice.defaults;
}
