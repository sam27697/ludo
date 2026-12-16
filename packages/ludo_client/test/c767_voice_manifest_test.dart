// Order 767: in-room voice adds the microphone and nothing else. The source
// manifest is checked everywhere; the MERGED manifest, which is what ships,
// is checked wherever a Gradle build has produced one. CI's client job
// builds the release bundle and runs this file with LUDO_MERGED_MANIFEST set,
// and there a missing manifest fails.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const String _record = 'android.permission.RECORD_AUDIO';
const String _modify = 'android.permission.MODIFY_AUDIO_SETTINGS';

/// WebRTC's NetworkMonitor needs it, or the first peer connection aborts the
/// app on its network thread (1.70.0 and 1.70.1 crashed this way).
const String _networkState = 'android.permission.ACCESS_NETWORK_STATE';

/// The permissions a manifest grants: every `uses-permission` (and the
/// sdk-23 form) not marked `tools:node="remove"`.
List<String> granted(String xml) {
  final RegExp tag = RegExp(
    r'<uses-permission(?:-sdk-23)?\b[^>]*>',
    multiLine: true,
  );
  final RegExp name = RegExp(r'android:name="([^"]+)"');
  return <String>[
    for (final RegExpMatch m in tag.allMatches(xml))
      if (!m.group(0)!.contains('tools:node="remove"'))
        ?name.firstMatch(m.group(0)!)?.group(1),
  ];
}

/// The hardware features a manifest asks for, removed ones left out.
List<String> features(String xml) {
  final RegExp tag = RegExp(r'<uses-feature\b[^>]*>', multiLine: true);
  final RegExp name = RegExp(r'android:name="([^"]+)"');
  return <String>[
    for (final RegExpMatch m in tag.allMatches(xml))
      if (!m.group(0)!.contains('tools:node="remove"'))
        ?name.firstMatch(m.group(0)!)?.group(1),
  ];
}

/// Order 775: the `android:required` value of the microphone feature, or null
/// when the manifest has no such line. A line marked `tools:node="remove"`
/// does not count: removing the declaration is not declaring it optional.
String? microphoneFeatureRequired(String xml) {
  final RegExp tag = RegExp(r'<uses-feature\b[^>]*>', multiLine: true);
  for (final RegExpMatch m in tag.allMatches(xml)) {
    final String text = m.group(0)!;
    if (text.contains('tools:node="remove"')) {
      continue;
    }
    final RegExpMatch? name = RegExp(r'android:name="([^"]+)"')
        .firstMatch(text);
    if (name?.group(1) != 'android.hardware.microphone') {
      continue;
    }
    return RegExp(r'android:required="([^"]*)"').firstMatch(text)?.group(1) ??
        'absent';
  }
  return null;
}

void expectOptionalMicrophone(String xml, String where) {
  expect(
    microphoneFeatureRequired(xml),
    'false',
    reason:
        '$where: expected <uses-feature android:name='
        '"android.hardware.microphone" android:required="false"/>, not '
        'removed and not required (Play drops devices without a microphone)',
  );
}

void expectVoicePermissions(String xml, String where) {
  final List<String> perms = granted(xml);
  expect(perms, contains(_record), reason: '$where: RECORD_AUDIO missing');
  expect(perms, contains(_modify), reason: '$where: MODIFY_AUDIO_SETTINGS');
  expect(
    perms,
    contains(_networkState),
    reason:
        '$where: ACCESS_NETWORK_STATE missing; WebRTC aborts the app when a '
        'voice connection starts without it',
  );
  expect(
    perms.where((String p) => p.contains('CAMERA')),
    isEmpty,
    reason: '$where: a CAMERA permission would ship',
  );
  expect(
    perms.where((String p) => p.contains('BLUETOOTH')),
    isEmpty,
    reason: '$where: a BLUETOOTH permission would ship',
  );
  expect(
    features(xml).where((String f) => f.contains('camera')),
    isEmpty,
    reason: '$where: a camera feature would ship',
  );
}

File? _mergedManifest() {
  final String? given = Platform.environment['LUDO_MERGED_MANIFEST'];
  if (given != null && given.isNotEmpty) {
    return File(given);
  }
  final Directory root = Directory('build/app/intermediates');
  if (!root.existsSync()) {
    return null;
  }
  for (final FileSystemEntity e in root.listSync(recursive: true)) {
    if (e is File &&
        e.path.endsWith('AndroidManifest.xml') &&
        e.path.contains('merged_manifest') &&
        !e.path.contains('aapt_friendly')) {
      return e;
    }
  }
  return null;
}

void main() {
  test('the source manifest asks for the mic and removes camera and '
      'bluetooth', () {
    final String xml = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    expectVoicePermissions(xml, 'source manifest');
    expectOptionalMicrophone(xml, 'source manifest');
    for (final String removed in <String>[
      'android.permission.CAMERA',
      'android.permission.BLUETOOTH',
      'android.permission.BLUETOOTH_ADMIN',
      'android.permission.BLUETOOTH_CONNECT',
      'android.permission.BLUETOOTH_SCAN',
    ]) {
      expect(
        RegExp('android:name="$removed"[^>]*tools:node="remove"').hasMatch(xml),
        isTrue,
        reason: '$removed is not marked tools:node="remove"',
      );
    }
  });

  test('a helper reads granted and removed permissions apart', () {
    const String xml = '''
<manifest xmlns:tools="http://schemas.android.com/tools">
  <uses-permission android:name="android.permission.RECORD_AUDIO"/>
  <uses-permission android:name="android.permission.CAMERA" tools:node="remove"/>
  <uses-permission android:maxSdkVersion="30" android:name="android.permission.BLUETOOTH"/>
</manifest>''';
    expect(granted(xml), <String>[
      'android.permission.RECORD_AUDIO',
      'android.permission.BLUETOOTH',
    ]);
  });

  test('a manifest without ACCESS_NETWORK_STATE fails the voice check', () {
    const String withoutNetworkState = '''
<manifest>
  <uses-permission android:name="android.permission.RECORD_AUDIO"/>
  <uses-permission android:name="android.permission.MODIFY_AUDIO_SETTINGS"/>
</manifest>''';
    const String removedNetworkState = '''
<manifest xmlns:tools="http://schemas.android.com/tools">
  <uses-permission android:name="android.permission.RECORD_AUDIO"/>
  <uses-permission android:name="android.permission.MODIFY_AUDIO_SETTINGS"/>
  <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" tools:node="remove"/>
</manifest>''';
    const String complete = '''
<manifest>
  <uses-permission android:name="android.permission.RECORD_AUDIO"/>
  <uses-permission android:name="android.permission.MODIFY_AUDIO_SETTINGS"/>
  <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE"/>
</manifest>''';
    expect(
      () => expectVoicePermissions(withoutNetworkState, 'inline'),
      throwsA(anything),
    );
    expect(
      () => expectVoicePermissions(removedNetworkState, 'inline'),
      throwsA(anything),
    );
    expectVoicePermissions(complete, 'inline');
  });

  test('order 775: the microphone check rejects required and a missing '
      'line', () {
    const String optional = '''
<manifest xmlns:tools="http://schemas.android.com/tools">
  <uses-feature android:name="android.hardware.microphone" android:required="false"/>
</manifest>''';
    const String reordered = '''
<manifest>
  <uses-feature android:required="false" android:name="android.hardware.microphone"/>
</manifest>''';
    const String needed = '''
<manifest>
  <uses-feature android:name="android.hardware.microphone" android:required="true"/>
</manifest>''';
    const String implicit = '''
<manifest>
  <uses-feature android:name="android.hardware.microphone"/>
</manifest>''';
    const String removed = '''
<manifest xmlns:tools="http://schemas.android.com/tools">
  <uses-feature android:name="android.hardware.microphone" android:required="false" tools:node="remove"/>
</manifest>''';
    const String other = '''
<manifest>
  <uses-feature android:name="android.hardware.camera" android:required="false"/>
</manifest>''';
    expect(microphoneFeatureRequired(optional), 'false');
    expect(microphoneFeatureRequired(reordered), 'false');
    expect(microphoneFeatureRequired(needed), 'true');
    expect(microphoneFeatureRequired(implicit), 'absent');
    expect(microphoneFeatureRequired(removed), isNull);
    expect(microphoneFeatureRequired(other), isNull);
    expect(microphoneFeatureRequired('<manifest/>'), isNull);
    expectOptionalMicrophone(optional, 'inline');
    expectOptionalMicrophone(reordered, 'inline');
    for (final String bad in <String>[needed, implicit, removed, other]) {
      expect(() => expectOptionalMicrophone(bad, 'inline'), throwsA(anything));
    }
    expect(() => expectOptionalMicrophone('', 'inline'), throwsA(anything));
  });

  final File? merged = _mergedManifest();
  final bool required =
      (Platform.environment['LUDO_MERGED_MANIFEST'] ?? '').isNotEmpty;
  test(
    'the merged manifest grants RECORD_AUDIO and no CAMERA or BLUETOOTH',
    () {
      expect(merged, isNotNull);
      expect(merged!.existsSync(), isTrue, reason: '${merged.path} missing');
      expectVoicePermissions(merged.readAsStringSync(), merged.path);
      expectOptionalMicrophone(merged.readAsStringSync(), merged.path);
    },
    skip: merged == null && !required
        ? 'no merged manifest here: build the app once (CI sets '
              'LUDO_MERGED_MANIFEST)'
        : false,
  );
}
