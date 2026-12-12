// Proof for order 762 item X263: home's board and glow are drawn once, in a
// still layer of their own (a RepaintBoundary), and only the drifting dice
// and pawns repaint as the backdrop moves.
//
// No seam is needed. Flutter reports every render object the framework paints
// through `debugOnProfilePaint`; the test counts those reports for each
// CustomPaint under HomeBackdrop while the idle motion runs for several
// ticks, and rasterises each layer to see which one holds the board. A
// failure names the counts and the command that reruns the case.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/home_brand.dart';

const String _rerun =
    'rerun: cd packages/ludo_client && flutter test '
    'test/c762_home_still_layer_test.dart';

const Size _screen = Size(412, 915);

/// The render object of [element], and every render object painted below
/// it, outside the subtree of [skip].
Iterable<RenderObject> _renderObjectsUnder(Element root, Widget skip) {
  final List<RenderObject> out = <RenderObject>[];
  void visit(Element e) {
    if (identical(e.widget, skip)) {
      return;
    }
    final RenderObject? ro = e.renderObject;
    if (e is RenderObjectElement && ro != null) {
      out.add(ro);
    }
    e.visitChildren(visit);
  }

  root.visitChildren(visit);
  return out;
}

RenderRepaintBoundary? _boundaryAbove(RenderObject object, RenderObject stop) {
  RenderObject? walker = object.parent;
  while (walker != null && !identical(walker, stop)) {
    if (walker is RenderRepaintBoundary) {
      return walker;
    }
    walker = walker.parent;
  }
  return null;
}

Future<bool> _opaqueAt(
  WidgetTester tester,
  RenderRepaintBoundary boundary,
  Offset where,
) async {
  final bool? result = await tester.runAsync<bool>(() async {
    final ui.Image image = await boundary.toImage();
    final ByteData? bytes = await image.toByteData();
    final int x = where.dx.round().clamp(0, image.width - 1);
    final int y = where.dy.round().clamp(0, image.height - 1);
    final int alpha = bytes!.getUint8((y * image.width + x) * 4 + 3);
    image.dispose();
    return alpha == 255;
  });
  return result!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'the board and glow paint once in their own layer; only the drift repaints',
    (WidgetTester tester) async {
      final bool idleBefore = homeIdleMotion;
      homeIdleMotion = true;
      final ProfilePaintCallback? hookBefore = debugOnProfilePaint;
      final Map<RenderObject, int> paints = <RenderObject, int>{};
      debugOnProfilePaint = (RenderObject object) {
        if (object is RenderCustomPaint) {
          paints[object] = (paints[object] ?? 0) + 1;
        }
      };
      addTearDown(() {
        homeIdleMotion = idleBefore;
        debugOnProfilePaint = hookBefore;
      });
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = _screen;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const Widget content = SizedBox.expand(key: Key('c762-content'));
      await tester.pumpWidget(
        const MaterialApp(home: HomeBackdrop(child: content)),
      );
      for (int i = 0; i < 6; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      // The binding checks its render debug variables before teardowns run,
      // so the hook is released here, once the counting is over.
      debugOnProfilePaint = hookBefore;

      final Element backdrop = tester.element(find.byType(HomeBackdrop));
      final RenderObject stack = tester.renderObject(
        find.descendant(
          of: find.byType(HomeBackdrop),
          matching: find.byType(Stack),
        ),
      );
      final List<RenderCustomPaint> layers = _renderObjectsUnder(
        backdrop,
        content,
      ).whereType<RenderCustomPaint>().toList();
      final String counts = <String>[
        for (final RenderCustomPaint l in layers) '${paints[l] ?? 0}',
      ].join(', ');

      expect(
        layers.length,
        greaterThanOrEqualTo(2),
        reason:
            'expected at least two CustomPaint layers under HomeBackdrop (a '
            'still one for board and glow, a drifting one), found '
            '${layers.length}; paint counts over 6 ticks: [$counts]. '
            '$_rerun',
      );

      final List<RenderCustomPaint> still = <RenderCustomPaint>[
        for (final RenderCustomPaint l in layers)
          if ((paints[l] ?? 0) == 1) l,
      ];
      final List<RenderCustomPaint> drifting = <RenderCustomPaint>[
        for (final RenderCustomPaint l in layers)
          if ((paints[l] ?? 0) >= 6) l,
      ];
      expect(
        still,
        isNotEmpty,
        reason:
            'expected a layer painted exactly once over 6 ticks of idle '
            'motion (the board and glow), but the paint counts are '
            '[$counts]: the board is repainted on every tick. $_rerun',
      );
      expect(
        drifting,
        isNotEmpty,
        reason:
            'expected a layer repainted on every tick (the drifting shapes), '
            'paint counts [$counts]. $_rerun',
      );
      expect(
        layers.length,
        still.length + drifting.length,
        reason:
            'expected every layer to be either still (1 paint) or drifting '
            '(a paint per tick), paint counts [$counts]. $_rerun',
      );

      final RenderRepaintBoundary? stillBoundary = _boundaryAbove(
        still.first,
        stack,
      );
      expect(
        stillBoundary,
        isNotNull,
        reason:
            'expected the still layer inside its own RepaintBoundary under '
            'the backdrop. $_rerun',
      );
      for (final RenderCustomPaint d in drifting) {
        expect(
          _boundaryAbove(d, stack),
          isNot(same(stillBoundary)),
          reason:
              'expected the drifting layer in a RepaintBoundary other than '
              'the still one. $_rerun',
        );
      }

      // The board sits at the foot of the screen, mid width.
      final Offset foot = Offset(_screen.width / 2, _screen.height - 40);
      expect(
        await _opaqueAt(tester, stillBoundary!, foot),
        isTrue,
        reason:
            'expected the still layer to hold the board (an opaque pixel at '
            '$foot). $_rerun',
      );
      for (final RenderCustomPaint d in drifting) {
        final RenderRepaintBoundary? b = _boundaryAbove(d, stack);
        if (b == null) {
          continue;
        }
        expect(
          await _opaqueAt(tester, b, foot),
          isFalse,
          reason:
              'expected the drifting layer to hold no board (an opaque pixel '
              'at $foot). $_rerun',
        );
      }
    },
  );
}
