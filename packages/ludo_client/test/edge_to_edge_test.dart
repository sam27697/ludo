// Proofs for edge-to-edge (lib/src/system_bars.dart and MainActivity.kt).
//
// targetSdk 35 and above makes Android 15+ draw the app under the system bars
// and any display cutout. Play's Android vitals flag an app that does not
// also ask for edge-to-edge on older versions ("Edge-to-edge may not display
// for all users"). Three things hold that decision in place:
//
//  1. MainActivity.kt asks for edge-to-edge before super.onCreate and calls no
//     deprecated window colour API, nor AndroidX's enableEdgeToEdge, which
//     calls them on older versions (Play reports the app for it). The themes
//     set the bar colours.
//  2. The bar style the app puts over its routes sets icon brightness, a fully
//     transparent status bar colour, and no navigation bar colour (a
//     navigation bar colour goes through the deprecated
//     Window.setNavigationBarColor).
//  3. LudoApp puts that style over every route, dark icons on the light
//     surface.
//
// The sheets keeping clear of the navigation bar are proved where each sheet
// is already tested (test/c658_leave_confirm_test.dart for the leave sheet).

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/system_bars.dart';
import 'package:path/path.dart' as p;

Directory _packageRoot() {
  bool isLudoClient(Directory dir) {
    final File pubspec = File(p.join(dir.path, 'pubspec.yaml'));
    return pubspec.existsSync() &&
        pubspec
            .readAsStringSync()
            .split('\n')
            .any((String line) => line.trim() == 'name: ludo_client');
  }

  Directory walker = Directory.current;
  for (int i = 0; i < 8; i++) {
    if (isLudoClient(walker)) {
      return walker;
    }
    final Directory nested = Directory(
      p.join(walker.path, 'packages', 'ludo_client'),
    );
    if (isLudoClient(nested)) {
      return nested;
    }
    if (walker.parent.path == walker.path) {
      break;
    }
    walker = walker.parent;
  }
  throw StateError(
    'could not locate the ludo_client package root from ${Directory.current.path}',
  );
}

String _mainActivity() {
  final File file = File(
    p.join(
      _packageRoot().path,
      'android',
      'app',
      'src',
      'main',
      'kotlin',
      'app',
      'fayad',
      'ludo',
      'MainActivity.kt',
    ),
  );
  return file.readAsStringSync();
}

/// The Kotlin source with every comment taken out, so a comment that names
/// an API does not count as a call to it.
String _code(String source) => source
    .replaceAll(RegExp(r'/\*.*?\*/', dotAll: true), '')
    .replaceAll(RegExp(r'//[^\n]*'), '');

void main() {
  group('MainActivity.kt', () {
    test('asks for edge-to-edge before super.onCreate', () {
      final String code = _code(_mainActivity());
      final RegExpMatch? onCreate = RegExp(
        r'override fun onCreate\(savedInstanceState: Bundle\?\) \{([^}]*)\}',
      ).firstMatch(code);
      expect(onCreate, isNotNull, reason: 'MainActivity overrides onCreate');
      final String body = onCreate!.group(1)!;
      final int edge = body.indexOf(
        'WindowCompat.setDecorFitsSystemWindows(window, false)',
      );
      final int sup = body.indexOf('super.onCreate(savedInstanceState)');
      expect(edge, greaterThanOrEqualTo(0), reason: 'onCreate: $body');
      expect(sup, greaterThan(edge), reason: 'onCreate: $body');
    });

    test('calls no deprecated window colour API', () {
      final String code = _code(_mainActivity());
      for (final String api in <String>[
        'enableEdgeToEdge',
        'EdgeToEdge.enable',
        'LAYOUT_IN_DISPLAY_CUTOUT_MODE',
        'statusBarColor',
        'navigationBarColor',
        'navigationBarDividerColor',
        'systemUiVisibility',
      ]) {
        expect(code, isNot(contains(api)), reason: '$api in MainActivity.kt');
      }
    });
  });

  group('themes', () {
    for (final String values in <String>['values', 'values-night']) {
      test('$values: both themes set the bar colours', () {
        final String xml = File(
          p.join(
            _packageRoot().path,
            'android/app/src/main/res/$values/styles.xml',
          ),
        ).readAsStringSync();
        final List<String> themes = RegExp(
          r'<style.*?</style>',
          dotAll: true,
        ).allMatches(xml).map((RegExpMatch m) => m.group(0)!).toList();
        expect(themes, hasLength(2));
        for (final String theme in themes) {
          expect(
            theme,
            contains(
              '<item name="android:statusBarColor">@android:color/transparent</item>',
            ),
          );
          expect(
            theme,
            contains(
              '<item name="android:navigationBarColor">@color/navigation_bar</item>',
            ),
          );
        }
      });
    }
  });

  group('systemBarsFor', () {
    for (final Brightness surface in Brightness.values) {
      test('a ${surface.name} surface sets icon brightness and clear bars', () {
        final SystemUiOverlayStyle style = systemBarsFor(surface);
        // Order 762 (X260): the status bar is fully transparent so the
        // surface shows through it. Issue 291: the navigation bar is set
        // transparent too, or MaterialApp's opaque black one stays.
        expect(style.statusBarColor, Colors.transparent);
        expect(style.statusBarColor?.toARGB32(), 0x00000000);
        expect(style.systemNavigationBarColor?.toARGB32(), 0x00000000);
        expect(style.systemNavigationBarDividerColor, isNull);
        final Brightness icons = surface == Brightness.light
            ? Brightness.dark
            : Brightness.light;
        expect(style.statusBarIconBrightness, icons);
        expect(style.systemNavigationBarIconBrightness, icons);
      });
    }
  });

  testWidgets('SystemBarsRegion puts the theme\'s bar style over its child', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.light),
        builder: (BuildContext context, Widget? child) =>
            SystemBarsRegion(child: child!),
        home: const SizedBox.expand(),
      ),
    );
    final AnnotatedRegion<SystemUiOverlayStyle> region = tester.widget(
      find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
    );
    expect(region.value, systemBarsFor(Brightness.light));
  });
}
