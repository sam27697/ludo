// Edge-to-edge and the system bars. targetSdk 35 and above makes Android 15+
// draw the app under the status bar, the navigation bar and any display
// cutout; MainActivity.kt asks for the same on older versions, and this file
// is the Dart half of that one decision.
//
// What is decided here, and only here:
//  - the engine is told the app is edge-to-edge ([enableEdgeToEdgeBars]), so
//    the mode it restores after a resume matches what the activity set;
//  - the colour of the bar icons ([systemBarsFor]), and both bars clear. The
//    app draws its own surface behind the bars, so the bars must carry no
//    colour of their own. Both colours are set to transparent on purpose:
//    MaterialApp sends SystemUiOverlayStyle.dark or .light on every theme
//    build, and both of those carry an opaque black navigation bar. The
//    engine applies only the fields a style sets, so a style that left the
//    navigation bar colour unset kept that black, and Android 8 to 14 showed
//    an opaque black strip over the app (issue 291). Android 15 and later
//    ignore bar colours, which is why it only showed below 15.
//
// Every control stays out of the insets through SafeArea on each screen and
// each sheet; nothing in this file moves a widget.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// The bar style for a surface drawn in [surface] brightness: dark icons on a
/// light surface, light icons on a dark one. Status bar and navigation bar
/// match, because the app's surface runs under both. Both bar colours are
/// transparent, to replace the black navigation bar MaterialApp sends (see the
/// file comment).
SystemUiOverlayStyle systemBarsFor(Brightness surface) {
  final bool light = surface == Brightness.light;
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: light ? Brightness.dark : Brightness.light,
    // iOS reads statusBarBrightness as the bar's background, the opposite
    // sense of the Android field above.
    statusBarBrightness: light ? Brightness.light : Brightness.dark,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarIconBrightness: light
        ? Brightness.dark
        : Brightness.light,
  );
}

/// Tells the engine the app runs edge-to-edge on every Android version.
/// Called once from `main` before `runApp`; the activity has already gone
/// edge-to-edge natively, this keeps the engine's own record in step.
Future<void> enableEdgeToEdgeBars() {
  return SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
}

/// Puts [systemBarsFor] the app theme's brightness over every route. A screen
/// that wants another style wraps itself in its own region, which wins
/// because it is painted above this one.
class SystemBarsRegion extends StatelessWidget {
  const SystemBarsRegion({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: systemBarsFor(Theme.of(context).brightness),
      child: child,
    );
  }
}
