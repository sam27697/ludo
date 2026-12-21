// Order 775: the microphone is optional hardware. The manifest declares it
// not required, so a device without one can install the app; this reads
// whether the device in hand has one, so the mic button is drawn only where
// it can work.

import 'package:flutter/services.dart';

import 'app_build.dart';
import 'diag_log.dart';

/// Whether the device has a microphone, as the platform answers
/// `hasMicrophone`. An answer that is not a bool, a platform error and a
/// missing platform side all read as true: an unknown answer must never hide
/// the button on a device that has a microphone.
Future<bool> readMicrophonePresent() async {
  try {
    final Object? value = await appBuildChannel.invokeMethod<Object>(
      'hasMicrophone',
    );
    diagD('mic', 'present', <String, Object?>{'answer': value});
    return value is bool ? value : true;
  } on PlatformException catch (error) {
    diagD('mic', 'present_unknown', diagError(error));
    return true;
  } on MissingPluginException {
    return true;
  }
}
