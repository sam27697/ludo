// `GET /app-ads.txt` (docs/PROTOCOL.md section 56): the IAB "authorized
// sellers for apps" file that lets AdMob check that ads in this app are sold
// by its own publisher account. The file must sit at the root of the
// developer website named on the Google Play listing.

/// Google's certification authority id for AdMob, fixed by Google.
const String admobCertificationId = 'f08c47fec0942fa0';

final RegExp _publisherIdPattern = RegExp(r'^pub-[0-9]{16}$');

/// The AdMob publisher id from `ADMOB_PUBLISHER_ID`: null when [raw] is null
/// or empty once trimmed, so the route answers 404. Throws FormatException
/// naming the variable when it is not `pub-` and 16 digits.
String? parseAdmobPublisherId(String? raw) {
  final String value = (raw ?? '').trim();
  if (value.isEmpty) {
    return null;
  }
  if (!_publisherIdPattern.hasMatch(value)) {
    throw const FormatException(
      'ADMOB_PUBLISHER_ID must be pub- followed by 16 digits',
    );
  }
  return value;
}

/// The whole file for [publisherId]: one line, the seller is this account.
String buildAppAdsTxt(String publisherId) =>
    'google.com, $publisherId, DIRECT, $admobCertificationId\n';
