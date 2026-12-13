// Order 767: in-room voice adds the microphone and nothing else. The source
// manifest is checked everywhere; the MERGED manifest, which is what ships,
// is checked wherever a Gradle build has produced one. CI's client job
// builds the release bundle and runs this file with LUDO_MERGED_MANIFEST set,
// and there a missing manifest fails.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const String _record = 'android.permission.RECORD_AUDIO';
const String _modify = 'android.permission.MODIFY_AUDIO_SETTINGS';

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

void expectVoicePermissions(String xml, String where) {
  final List<String> perms = granted(xml);
  expect(perms, contains(_record), reason: '$where: RECORD_AUDIO missing');
  expect(perms, contains(_modify), reason: '$where: MODIFY_AUDIO_SETTINGS');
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

  final File? merged = _mergedManifest();
  final bool required =
      (Platform.environment['LUDO_MERGED_MANIFEST'] ?? '').isNotEmpty;
  test(
    'the merged manifest grants RECORD_AUDIO and no CAMERA or BLUETOOTH',
    () {
      expect(merged, isNotNull);
      expect(merged!.existsSync(), isTrue, reason: '${merged.path} missing');
      expectVoicePermissions(merged.readAsStringSync(), merged.path);
    },
    skip: merged == null && !required
        ? 'no merged manifest here: build the app once (CI sets '
              'LUDO_MERGED_MANIFEST)'
        : false,
  );
}
