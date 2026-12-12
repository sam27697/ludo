// Proof for order 762 item X262: the Android splash is home's top colour, so
// the first frame the player sees is the colour home opens on, not white.
//
// A file-content test over android/app/src/main/res. Home's top colour is
// HomeColors.skyTop (the top stop of the backdrop gradient in
// lib/src/home_brand.dart); the expectation is read from that constant, never
// copied. Resources are resolved the way the platform does: a reference to
// @color/name is looked up in the same qualifier directory, then in values/.
//
//  - values/ and values-night/: the LaunchTheme window background (a colour
//    or the launch drawable, in drawable/ and drawable-v21/) is skyTop;
//  - values-v31/ and values-night-v31/: the LaunchTheme sets
//    android:windowSplashScreenBackground to skyTop, because Android 12 and
//    later draw their own splash from that item, not from the window
//    background.
//
// Fixture paths are resolved from the repository root, found by walking up
// from the working directory to the package root.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/home_brand.dart';
import 'package:path/path.dart' as p;

Directory _packageRoot() {
  Directory walker = Directory.current;
  for (int i = 0; i < 8; i++) {
    final File pubspec = File(p.join(walker.path, 'pubspec.yaml'));
    if (pubspec.existsSync() &&
        pubspec
            .readAsStringSync()
            .split('\n')
            .any((String l) => l.trim() == 'name: ludo_client')) {
      return walker;
    }
    final Directory nested = Directory(
      p.join(walker.path, 'packages', 'ludo_client'),
    );
    if (File(p.join(nested.path, 'pubspec.yaml')).existsSync()) {
      return nested;
    }
    if (walker.parent.path == walker.path) {
      break;
    }
    walker = walker.parent;
  }
  throw StateError(
    'could not locate the ludo_client package root from '
    '${Directory.current.path}',
  );
}

String get _res =>
    p.join(_packageRoot().path, 'android', 'app', 'src', 'main', 'res');

const String _rerun =
    'rerun: cd packages/ludo_client && flutter test '
    'test/c762_splash_colour_test.dart';

/// The 6 digit upper case hex of an opaque colour, "RRGGBB".
String _hex(int argb) =>
    (argb & 0xFFFFFF).toRadixString(16).toUpperCase().padLeft(6, '0');

String get _home => _hex(HomeColors.skyTop.toARGB32());

String _read(String relative) {
  final File f = File(p.join(_res, relative));
  if (!f.existsSync()) {
    fail(
      'expected $relative under android/app/src/main/res to exist and carry '
      'the splash colour $_home (home top colour), but the file is missing. '
      '$_rerun',
    );
  }
  return f.readAsStringSync();
}

String _stripComments(String xml) =>
    xml.replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '');

/// The value of `<item name="[name]">` inside the style [style], or null.
String? _styleItem(String xml, String style, String name) {
  final RegExpMatch? block = RegExp(
    '<style\\s+name="$style"[^>]*>(.*?)</style>',
    dotAll: true,
  ).firstMatch(_stripComments(xml));
  if (block == null) {
    return null;
  }
  final RegExpMatch? item = RegExp(
    '<item\\s+name="$name"[^>]*>\\s*([^<]*?)\\s*</item>',
  ).firstMatch(block.group(1)!);
  return item?.group(1);
}

/// Resolves [value] to "RRGGBB" in the qualifier directory [dir] ("values",
/// "values-night", ...), or returns a description of why it is not a plain
/// opaque colour.
String _resolve(String value, String dir) {
  if (value.startsWith('#')) {
    final String digits = value.substring(1).toUpperCase();
    if (digits.length == 6) {
      return digits;
    }
    if (digits.length == 8 && digits.startsWith('FF')) {
      return digits.substring(2);
    }
    return 'a colour that is not opaque ($value)';
  }
  switch (value) {
    case '@android:color/white':
      return 'FFFFFF';
    case '@android:color/black':
      return '000000';
    case '@android:color/transparent':
      return 'a transparent colour ($value)';
  }
  final RegExpMatch? ref = RegExp(r'^@color/(\w+)$').firstMatch(value);
  if (ref != null) {
    for (final String d in <String>[dir, 'values']) {
      final File f = File(p.join(_res, d, 'colors.xml'));
      if (!f.existsSync()) {
        continue;
      }
      final RegExpMatch? c = RegExp(
        '<color\\s+name="${ref.group(1)}"[^>]*>\\s*([^<]*?)\\s*</color>',
      ).firstMatch(_stripComments(f.readAsStringSync()));
      if (c != null) {
        return _resolve(c.group(1)!, dir);
      }
    }
    return 'an unresolved colour reference ($value)';
  }
  return 'something that is not a colour ($value)';
}

/// The colour of the first full-bleed item of the launch drawable [drawable]
/// ("drawable" or "drawable-v21"), as seen from the qualifier [dir].
String _launchDrawableColour(String drawable, String dir) {
  final String xml = _stripComments(_read('$drawable/launch_background.xml'));
  final RegExpMatch? first = RegExp(r'<item\s+android:drawable="([^"]+)"\s*/>')
      .firstMatch(xml);
  if (first == null) {
    return 'no colour item in $drawable/launch_background.xml';
  }
  return _resolve(first.group(1)!, dir);
}

void main() {
  for (final String dir in <String>['values', 'values-night']) {
    test('$dir: LaunchTheme window background is home top colour', () {
      final String? bg = _styleItem(
        _read('$dir/styles.xml'),
        'LaunchTheme',
        'android:windowBackground',
      );
      expect(
        bg,
        isNotNull,
        reason: '$dir/styles.xml LaunchTheme sets no windowBackground. $_rerun',
      );
      final String shown;
      if (bg!.startsWith('@drawable/')) {
        final String name = bg.substring('@drawable/'.length);
        expect(
          name,
          'launch_background',
          reason: '$dir/styles.xml LaunchTheme uses drawable $name. $_rerun',
        );
        for (final String drawable in <String>['drawable', 'drawable-v21']) {
          expect(
            _launchDrawableColour(drawable, dir),
            _home,
            reason:
                '$drawable/launch_background.xml (the LaunchTheme window '
                'background in $dir) must be home top colour #$_home. '
                '$_rerun',
          );
        }
        return;
      } else {
        shown = _resolve(bg, dir);
      }
      expect(
        shown,
        _home,
        reason:
            '$dir/styles.xml LaunchTheme windowBackground "$bg" must be home '
            'top colour #$_home. $_rerun',
      );
    });
  }

  for (final String dir in <String>['values-v31', 'values-night-v31']) {
    test('$dir: LaunchTheme splash background is home top colour', () {
      final String? bg = _styleItem(
        _read('$dir/styles.xml'),
        'LaunchTheme',
        'android:windowSplashScreenBackground',
      );
      expect(
        bg,
        isNotNull,
        reason:
            '$dir/styles.xml LaunchTheme sets no '
            'android:windowSplashScreenBackground. $_rerun',
      );
      expect(
        _resolve(bg!, dir),
        _home,
        reason:
            '$dir/styles.xml windowSplashScreenBackground "$bg" must be home '
            'top colour #$_home. $_rerun',
      );
    });
  }
}
