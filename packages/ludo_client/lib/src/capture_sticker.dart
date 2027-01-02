// Stickers on the seats' yards, an extension of the capture gloat
// (capture_gloat.dart). A capture shows a cheeky sticker on the capturer's
// yard and a sad one on each captured seat's yard, each phone seeing the
// moment from its own seat: the capturer sees only the cheeky one, a
// captured player only their own sad one, everyone else both, smaller. A
// seat stuck at home for several turns in a row (stuck_home_counter.dart)
// gets a sad sticker with the count and a short line, on every phone.
//
// Everything here is drawn: painted shapes in the seat colour, never a
// glyph, an emoji or an image file. Which design shows is read off what the
// server already sent (the `moved` frame, the stuck count), so every phone
// and every test run picks the same one; nothing here is random and nothing
// here touches the game. The stickers move the way the face does
// (gloatPoseAt), hold still under reduced motion, take no tap and make no
// sound of their own.

import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../l10n/gen/app_localizations.dart';
import 'board_geometry.dart';
import 'capture_gloat.dart';
import 'stuck_home_counter.dart';
import 'theme.dart';

/// Which feeling a sticker shows.
enum StickerMood {
  /// The capturer's cheeky sticker.
  mock,

  /// A captured seat's sad sticker.
  sad,

  /// The stuck-at-home sticker.
  stuck,
}

/// Designs per mood. The stuck sticker has one design; its line varies.
const int kMockStickerVariants = 4;
const int kSadStickerVariants = 4;

/// Side of a sticker on the viewer's own seat, and of the stuck sticker on
/// any seat, in board cells: the free two by two cells beside the yard's die
/// spot, on the side toward the board's middle.
const double kStickerOwnCells = 2;

/// Side of a sticker a third party sees, in board cells.
const double kStickerSmallCells = 1.4;

/// How long the stuck sticker stays up, and its closing rise and fade. Long
/// enough to read its line once.
const Duration kStuckStickerLife = Duration(milliseconds: 3200);
const Duration kStuckStickerExit = Duration(milliseconds: 300);

/// The line's type size before the screen's text scaler.
const double kStuckLineFontSize = 11;

/// A number from a capture's `moved` frame that picks the stickers'
/// designs: the same frame gives the same number on every phone.
int captureStickerSeed({
  required int seat,
  required int token,
  required int? from,
  required int? to,
  required List<int> capturedSeats,
}) {
  int h = 17;
  void mix(int value) {
    h = (h * 31 + value + 7) & 0x3fffffff;
  }

  mix(seat);
  mix(token);
  mix(from ?? -2);
  mix(to ?? -2);
  for (final int victim in capturedSeats) {
    mix(victim);
  }
  return h;
}

/// The design for [mood] on [seat]'s yard for the capture [seed] names.
/// The seat goes into it, so two captured seats in one move may differ.
int captureStickerVariant(int seed, StickerMood mood, int seat) {
  final int count = mood == StickerMood.mock
      ? kMockStickerVariants
      : kSadStickerVariants;
  final int salt = mood == StickerMood.mock ? 3 : 11;
  return ((seed ~/ 3) + seat * salt + (seed % 5)) % count;
}

/// One sticker on one seat's yard.
@immutable
class SeatSticker {
  const SeatSticker({
    required this.seat,
    required this.mood,
    required this.variant,
    required this.small,
  });

  final int seat;
  final StickerMood mood;
  final int variant;

  /// True when drawn at [kStickerSmallCells] for a third party.
  final bool small;

  @override
  bool operator ==(Object other) =>
      other is SeatSticker &&
      other.seat == seat &&
      other.mood == mood &&
      other.variant == variant &&
      other.small == small;

  @override
  int get hashCode => Object.hash(seat, mood, variant, small);

  @override
  String toString() =>
      'SeatSticker(seat $seat, ${mood.name} $variant${small ? ', small' : ''})';
}

/// What the phone of [viewer] (null: a spectator) shows for [gloat]. The
/// capturer sees the cheeky sticker on their own yard. A captured player
/// sees their own sad sticker. Anyone else sees both, small.
List<SeatSticker> captureStickersFor({
  required int? viewer,
  required BoardGloat gloat,
}) {
  final int capturer = gloat.seat;
  if (capturer < 0 || capturer > 3) {
    return const <SeatSticker>[];
  }
  final List<int> victims = <int>[
    for (final int seat in gloat.captured.toSet())
      if (seat >= 0 && seat <= 3 && seat != capturer) seat,
  ];
  SeatSticker mock({required bool small}) => SeatSticker(
    seat: capturer,
    mood: StickerMood.mock,
    variant: captureStickerVariant(
      gloat.stickerSeed,
      StickerMood.mock,
      capturer,
    ),
    small: small,
  );
  SeatSticker sad(int seat, {required bool small}) => SeatSticker(
    seat: seat,
    mood: StickerMood.sad,
    variant: captureStickerVariant(gloat.stickerSeed, StickerMood.sad, seat),
    small: small,
  );
  if (viewer == capturer) {
    return <SeatSticker>[mock(small: false)];
  }
  if (viewer != null && victims.contains(viewer)) {
    return <SeatSticker>[sad(viewer, small: false)];
  }
  return <SeatSticker>[
    mock(small: true),
    for (final int seat in victims) sad(seat, small: true),
  ];
}

/// The stuck sticker the screen holds: [seat] has been stuck at home for
/// [count] turns. A new [serial] is a new sticker.
@immutable
class StuckSticker {
  const StuckSticker({
    required this.seat,
    required this.count,
    required this.serial,
  });

  final int seat;
  final int count;
  final int serial;
}

/// The phrase for [count] stuck turns, in the screen's language.
String stuckHomeLine(AppLocalizations l, int count) {
  switch (stuckHomePhraseIndex(count)) {
    case 0:
      return l.stuckHomeLine1(count);
    case 1:
      return l.stuckHomeLine2(count);
    default:
      return l.stuckHomeLine3(count);
  }
}

/// The 6 by 6 yard of [seat] as the board draws it for [mySeat], in
/// pixels of a board whose cell is [cellSize].
Rect viewedYardRect(int seat, int? mySeat, double cellSize) {
  final BoardCell origin = yardQuadrantOrigin(seat);
  final int quarters = viewQuarters(mySeat);
  const int far = yardQuadrantSide - 1;
  int minCol = 1 << 20;
  int minRow = 1 << 20;
  for (final BoardCell corner in <BoardCell>[
    BoardCell(origin.col, origin.row),
    BoardCell(origin.col + far, origin.row),
    BoardCell(origin.col, origin.row + far),
    BoardCell(origin.col + far, origin.row + far),
  ]) {
    final BoardCell viewed = toView(corner, quarters);
    minCol = math.min(minCol, viewed.col);
    minRow = math.min(minRow, viewed.row);
  }
  return Rect.fromLTWH(
    minCol * cellSize,
    minRow * cellSize,
    yardQuadrantSide * cellSize,
    yardQuadrantSide * cellSize,
  );
}

/// Where a sticker sits on [yard]: the middle of the free two by two cells
/// beside the die spot on the side toward the board's middle, clear of the
/// die, the voice control at the outer edge and the track.
Offset stickerCentre(Rect yard, double cellSize) {
  final bool yardAtLeft = yard.left < cellSize / 2;
  return Offset(
    yard.left + (yardAtLeft ? 5 : 1) * cellSize,
    yard.top + 3 * cellSize,
  );
}

/// Drawn by the board's overlay slot above the tokens: [child] (the thrown
/// die, when one is flying) keeps its own slot, the stickers lie over it.
/// The stickers take no tap.
class BoardStickerOverlay extends StatelessWidget {
  const BoardStickerOverlay({
    super.key,
    required this.mySeat,
    required this.names,
    this.gloat,
    this.stuck,
    this.child,
  });

  final int? mySeat;

  /// Seat names for the stickers' screen-reader labels.
  final Map<int, String> names;

  /// The capture gloat up now, or null.
  final BoardGloat? gloat;

  /// The stuck sticker up now, or null.
  final StuckSticker? stuck;

  /// The thrown die, or null.
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.none,
      children: <Widget>[
        child ?? const SizedBox.shrink(),
        IgnorePointer(
          key: const Key('board-sticker-layer'),
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final double side = math.min(
                constraints.maxWidth,
                constraints.maxHeight,
              );
              if (!side.isFinite || side <= 0) {
                return const SizedBox.shrink();
              }
              return Stack(
                clipBehavior: Clip.none,
                children: _stickers(context, side / 15),
              );
            },
          ),
        ),
      ],
    );
  }

  List<Widget> _stickers(BuildContext context, double cellSize) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final List<Widget> out = <Widget>[];
    final Set<int> taken = <int>{};
    final BoardGloat? up = gloat;
    if (up != null) {
      for (final SeatSticker sticker in captureStickersFor(
        viewer: mySeat,
        gloat: up,
      )) {
        taken.add(sticker.seat);
        final String name = names[sticker.seat] ?? '${sticker.seat + 1}';
        out.add(
          _place(
            cellSize,
            sticker.seat,
            sticker.small ? kStickerSmallCells : kStickerOwnCells,
            _CaptureStickerView(
              key: Key('capture-sticker-${sticker.mood.name}-${sticker.seat}'),
              sticker: sticker,
              serial: up.serial,
              yielding: up.yielding,
              cellSize: cellSize,
              label: sticker.mood == StickerMood.mock
                  ? loc.captureStickerMockLabel(name)
                  : loc.captureStickerSadLabel(name),
            ),
          ),
        );
      }
    }
    final StuckSticker? stuckUp = stuck;
    // A capture on the same seat is the newer moment; the stuck sticker
    // gives way to it.
    if (stuckUp != null &&
        stuckUp.seat >= 0 &&
        stuckUp.seat <= 3 &&
        !taken.contains(stuckUp.seat)) {
      final Rect yard = viewedYardRect(stuckUp.seat, mySeat, cellSize);
      final String name = names[stuckUp.seat] ?? '${stuckUp.seat + 1}';
      out.add(
        Positioned.fromRect(
          rect: yard,
          child: StuckStickerView(
            key: Key('stuck-sticker-${stuckUp.seat}'),
            sticker: stuckUp,
            yard: yard,
            cellSize: cellSize,
            own: stuckUp.seat == mySeat,
            label: loc.stuckHomeLabel(name, stuckUp.count),
            line: stuckHomeLine(loc, stuckUp.count),
          ),
        ),
      );
    }
    return out;
  }

  Widget _place(double cellSize, int seat, double cells, Widget child) {
    final Rect yard = viewedYardRect(seat, mySeat, cellSize);
    final Offset centre = stickerCentre(yard, cellSize);
    final double side = cells * cellSize;
    return Positioned(
      left: centre.dx - side / 2,
      top: centre.dy - side / 2,
      width: side,
      height: side,
      child: child,
    );
  }
}

/// A clock that runs one sticker's life, restarted by a new serial and sent
/// straight to its exit by [yielding], the way the face's own clock is.
mixin _StickerClock<T extends StatefulWidget>
    on State<T>, SingleTickerProviderStateMixin<T> {
  late final AnimationController clock;

  Duration get life;
  Duration get exit;

  void startClock() {
    clock = AnimationController(vsync: this, duration: life)..forward();
  }

  void restartClock() => clock.forward(from: 0);

  void yieldClock() {
    final double exitAt = (life - exit).inMicroseconds / life.inMicroseconds;
    if (clock.value < exitAt) {
      clock.forward(from: exitAt);
    }
  }

  GloatPose poseNow(BuildContext context, double cellSize) => gloatPoseAt(
    life * clock.value,
    life: life,
    exit: exit,
    reduced: MediaQuery.disableAnimationsOf(context),
    cellSize: cellSize,
  );

  @override
  void dispose() {
    clock.dispose();
    super.dispose();
  }
}

Widget _posed(GloatPose pose, Widget child) => Opacity(
  opacity: pose.opacity,
  child: Transform.translate(
    offset: Offset(0, pose.rise),
    child: Transform.rotate(
      angle: pose.radians,
      child: Transform.scale(scale: pose.scale, child: child),
    ),
  ),
);

class _CaptureStickerView extends StatefulWidget {
  const _CaptureStickerView({
    super.key,
    required this.sticker,
    required this.serial,
    required this.yielding,
    required this.cellSize,
    required this.label,
  });

  final SeatSticker sticker;
  final int serial;
  final bool yielding;
  final double cellSize;
  final String label;

  @override
  State<_CaptureStickerView> createState() => _CaptureStickerViewState();
}

class _CaptureStickerViewState extends State<_CaptureStickerView>
    with SingleTickerProviderStateMixin, _StickerClock<_CaptureStickerView> {
  @override
  Duration get life => kCaptureGloatLife;

  @override
  Duration get exit => kCaptureGloatExit;

  @override
  void initState() {
    super.initState();
    startClock();
    if (widget.yielding) {
      yieldClock();
    }
  }

  @override
  void didUpdateWidget(covariant _CaptureStickerView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.serial != widget.serial) {
      restartClock();
    } else if (widget.yielding && !oldWidget.yielding) {
      yieldClock();
    }
  }

  @override
  Widget build(BuildContext context) {
    // Labelled so TalkBack can find it, never a live region: the capture
    // itself is already announced once (C-588 D3), and a second voice for
    // the same moment would be noise.
    return Semantics(
      container: true,
      label: widget.label,
      child: ExcludeSemantics(
        child: AnimatedBuilder(
          animation: clock,
          builder: (BuildContext context, Widget? child) =>
              _posed(poseNow(context, widget.cellSize), child!),
          child: CustomPaint(
            size: Size.infinite,
            painter: StickerPainter(
              mood: widget.sticker.mood,
              variant: widget.sticker.variant,
              color: LudoColors.seats[widget.sticker.seat.clamp(0, 3)],
            ),
          ),
        ),
      ),
    );
  }
}

/// The stuck sticker on a whole [yard]: the sad face with the count in the
/// cells beside the die spot, and the line clear of the face, the count and
/// the yard's tokens. One live region, announced once.
class StuckStickerView extends StatefulWidget {
  const StuckStickerView({
    super.key,
    required this.sticker,
    required this.yard,
    required this.cellSize,
    required this.label,
    required this.line,
    this.own = false,
  });

  final StuckSticker sticker;

  /// The yard's own rect on the board; this widget fills it.
  final Rect yard;
  final double cellSize;
  final String label;
  final String line;

  /// True on the viewer's own seat, whose yard holds no die.
  final bool own;

  @override
  State<StuckStickerView> createState() => _StuckStickerViewState();
}

class _StuckStickerViewState extends State<StuckStickerView>
    with SingleTickerProviderStateMixin, _StickerClock<StuckStickerView> {
  @override
  Duration get life => kStuckStickerLife;

  @override
  Duration get exit => kStuckStickerExit;

  @override
  void initState() {
    super.initState();
    startClock();
  }

  @override
  void didUpdateWidget(covariant StuckStickerView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sticker.serial != widget.sticker.serial) {
      restartClock();
    }
  }

  @override
  Widget build(BuildContext context) {
    final double cell = widget.cellSize;
    final Rect yard = widget.yard;
    final Offset centre = stickerCentre(yard, cell) - yard.topLeft;
    final double side = kStickerOwnCells * cell;
    final Rect lineBox = widget.own ? _besideFace() : _pastTokens();
    final int seat = widget.sticker.seat.clamp(0, 3);
    return Semantics(
      container: true,
      liveRegion: true,
      label: widget.label,
      child: ExcludeSemantics(
        child: AnimatedBuilder(
          animation: clock,
          // Built once: choosing the wrap lays the text out many times.
          child: _StuckLine(
            key: Key('stuck-sticker-line-${widget.sticker.seat}'),
            seat: seat,
            text: widget.line,
            cellSize: cell,
            preferredLines: widget.own ? 1 : 2,
          ),
          builder: (BuildContext context, Widget? line) {
            final GloatPose pose = poseNow(context, cell);
            return Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                Positioned(
                  left: centre.dx - side / 2,
                  top: centre.dy - side / 2,
                  width: side,
                  height: side,
                  child: _posed(
                    pose,
                    _StuckFace(seat: seat, count: widget.sticker.count),
                  ),
                ),
                Positioned.fromRect(
                  rect: lineBox,
                  child: Opacity(
                    opacity: pose.opacity,
                    child: Transform.translate(
                      offset: Offset(0, pose.rise),
                      child: line,
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// On the viewer's own seat: between the two token rows, from the yard's
  /// outer edge to the face, short of the count in either text direction.
  Rect _besideFace() {
    final double cell = widget.cellSize;
    final double face = stickerCentre(widget.yard, cell).dx - widget.yard.left;
    // The face's half side, the count's overhang and a little air.
    final double clear = (kStickerOwnCells / 2 + 0.22) * cell;
    final double margin = cell * 0.12;
    final bool faceAtRight = face > widget.yard.width / 2;
    return Rect.fromLTRB(
      faceAtRight ? margin : face + clear,
      1.95 * cell,
      faceAtRight ? face - clear : widget.yard.width - margin,
      4.05 * cell,
    );
  }

  /// On any other seat the die has the middle, so the line takes the strip
  /// past the token row nearest the board's middle, across the whole yard.
  Rect _pastTokens() {
    final double cell = widget.cellSize;
    final bool yardOnTop = widget.yard.top < cell / 2;
    final double margin = cell * 0.06;
    return Rect.fromLTRB(
      margin,
      yardOnTop ? 4.94 * cell : 0.02 * cell,
      widget.yard.width - margin,
      yardOnTop ? 5.98 * cell : 1.06 * cell,
    );
  }
}

class _StuckFace extends StatelessWidget {
  const _StuckFace({required this.seat, required this.count});

  final int seat;
  final int count;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double s = constraints.biggest.shortestSide;
        final double badge = s * 0.42;
        return Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            Positioned.fill(
              child: CustomPaint(
                painter: StickerPainter(
                  mood: StickerMood.stuck,
                  variant: 0,
                  color: LudoColors.seats[seat],
                ),
              ),
            ),
            // The count, at the sticker's top end corner.
            PositionedDirectional(
              top: -badge * 0.2,
              end: -badge * 0.2,
              width: badge,
              height: badge,
              child: DecoratedBox(
                key: const Key('stuck-sticker-count'),
                decoration: BoxDecoration(
                  color: LudoColors.ink,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: LudoColors.paperElevated,
                    width: math.max(1, s * 0.03),
                  ),
                ),
                child: Padding(
                  padding: EdgeInsets.all(badge * 0.14),
                  child: FittedBox(
                    child: Text(
                      count.toString(),
                      textScaler: TextScaler.noScaling,
                      style: const TextStyle(
                        color: LudoColors.paperElevated,
                        fontFamily: kLudoFontFamily,
                        fontFamilyFallback: kLudoFontFallbacks,
                        fontWeight: FontWeight.w800,
                        fontSize: kGloatLineFontSize,
                        height: 1,
                        decoration: TextDecoration.none,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// The stuck line: a pale pill with a rim in the seat colour, wrapped so its
/// text draws as large as its box allows and scaled down only to fit it.
class _StuckLine extends StatelessWidget {
  const _StuckLine({
    super.key,
    required this.seat,
    required this.text,
    required this.cellSize,
    required this.preferredLines,
  });

  final int seat;
  final String text;
  final double cellSize;

  /// The line count kept when another would draw the text no larger.
  final int preferredLines;

  @override
  Widget build(BuildContext context) {
    final TextStyle style = DefaultTextStyle.of(context).style.merge(
      const TextStyle(
        color: LudoColors.ink,
        fontFamily: kLudoFontFamily,
        fontFamilyFallback: kLudoFontFallbacks,
        fontSize: kStuckLineFontSize,
        fontWeight: FontWeight.w700,
        height: 1.15,
        decoration: TextDecoration.none,
      ),
    );
    final EdgeInsets padding = EdgeInsets.symmetric(
      horizontal: cellSize * 0.25,
      vertical: cellSize * 0.08,
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) => Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth:
                  _wrapWidth(context, style, padding.deflateSize(box.biggest)) +
                  padding.horizontal,
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: LudoColors.paperElevated,
                borderRadius: BorderRadius.circular(cellSize * 0.4),
                border: Border.all(
                  color: LudoColors.seats[seat],
                  width: math.max(1.5, cellSize * 0.08),
                ),
              ),
              child: Padding(
                padding: padding,
                child: Text(
                  text,
                  textAlign: TextAlign.center,
                  textWidthBasis: TextWidthBasis.longestLine,
                  style: style,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The wrap width whose lines, fitted into [room], draw the largest. Each
  /// line count is tried at the narrowest width that still gives it.
  double _wrapWidth(BuildContext context, TextStyle style, Size room) {
    final TextPainter painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textAlign: TextAlign.center,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      textWidthBasis: TextWidthBasis.longestLine,
      textHeightBehavior: DefaultTextHeightBehavior.maybeOf(context),
    );
    int linesAt(double width) {
      painter.layout(maxWidth: width);
      return painter.computeLineMetrics().length;
    }

    painter.layout();
    // Never narrower than the longest word, so no word is broken.
    final double narrowest = painter.minIntrinsicWidth.ceilToDouble();
    final double widest = painter.maxIntrinsicWidth.ceilToDouble();
    final int most = linesAt(narrowest);
    double best = widest;
    double bestScale = 0;
    for (final int lines in <int>[
      preferredLines,
      for (int n = 1; n <= most; n++)
        if (n != preferredLines) n,
    ]) {
      double low = narrowest;
      double high = widest;
      while (high - low > 0.5) {
        final double mid = (low + high) / 2;
        if (linesAt(mid) > lines) {
          low = mid;
        } else {
          high = mid;
        }
      }
      painter.layout(maxWidth: high);
      final double scale = math.min(
        1,
        math.min(room.width / painter.width, room.height / painter.height),
      );
      if (scale > bestScale + 0.001) {
        best = high;
        bestScale = scale;
      }
    }
    painter.dispose();
    return best;
  }
}

/// Fill of a tear or a sweat drop.
const Color _dropColor = Color(0xFF4DF0E0);

/// Fill of a tongue.
const Color _tongueColor = Color(0xFFFF4FA0);

/// Fill of the little rain cloud.
const Color _cloudColor = LudoColorsDark.inkMuted;

/// One sticker: a pale die-cut rim around a disc in the seat colour, and a
/// face drawn in ink. [variant] picks the face within its [mood]. Painted,
/// never a glyph.
class StickerPainter extends CustomPainter {
  const StickerPainter({
    required this.mood,
    required this.variant,
    required this.color,
  });

  final StickerMood mood;
  final int variant;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final double s = size.shortestSide;
    if (s <= 0) {
      return;
    }
    canvas.save();
    canvas.translate((size.width - s) / 2, (size.height - s) / 2);
    final Offset c = Offset(s / 2, s / 2);
    canvas.drawCircle(c, s / 2, Paint()..color = LudoColors.paperElevated);
    canvas.drawCircle(
      c,
      s / 2 - math.max(0.5, s * 0.01),
      Paint()
        ..color = LudoColors.ink.withValues(alpha: 0.5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1, s * 0.02),
    );
    canvas.drawCircle(c, s * 0.41, Paint()..color = color);
    final _Pen pen = _Pen(canvas, s);
    switch (mood) {
      case StickerMood.mock:
        _mock(pen, variant % kMockStickerVariants);
      case StickerMood.sad:
        _sad(pen, variant % kSadStickerVariants);
      case StickerMood.stuck:
        _bored(pen);
    }
    canvas.restore();
  }

  void _mock(_Pen p, int v) {
    switch (v) {
      case 0:
        // Wink and tongue out.
        p.curve(0.31, 0.44, 0.37, 0.36, 0.43, 0.44);
        p.dot(0.63, 0.42, 0.04);
        p.curve(0.33, 0.57, 0.50, 0.72, 0.67, 0.57);
        p.blob(<double>[0.52, 0.645, 0.66, 0.64, 0.60, 0.77], _tongueColor);
      case 1:
        // Smirk under one raised brow.
        p.line(0.30, 0.35, 0.43, 0.37);
        p.curve(0.56, 0.33, 0.63, 0.25, 0.70, 0.32);
        p.line(0.31, 0.43, 0.43, 0.43);
        p.dot(0.37, 0.455, 0.035);
        p.line(0.57, 0.42, 0.69, 0.42);
        p.dot(0.63, 0.445, 0.035);
        p.curve(0.38, 0.63, 0.58, 0.67, 0.69, 0.55);
      case 2:
        // Dark glasses and a grin.
        p.fillRRect(0.26, 0.36, 0.47, 0.48, LudoColors.ink);
        p.fillRRect(0.53, 0.36, 0.74, 0.48, LudoColors.ink);
        p.line(0.46, 0.39, 0.54, 0.39);
        p.line(0.30, 0.385, 0.35, 0.385, color: LudoColors.paperElevated);
        p.curve(0.35, 0.60, 0.52, 0.71, 0.67, 0.57);
      default:
        // Squeezed eyes, open laugh.
        p.polyline(<double>[0.31, 0.37, 0.42, 0.43, 0.31, 0.49]);
        p.polyline(<double>[0.69, 0.37, 0.58, 0.43, 0.69, 0.49]);
        p.mouth(0.33, 0.56, 0.67, 0.56, 0.80);
    }
  }

  void _sad(_Pen p, int v) {
    switch (v) {
      case 0:
        // Worried brows and one tear.
        p.line(0.30, 0.37, 0.43, 0.32);
        p.line(0.57, 0.32, 0.70, 0.37);
        p.dot(0.37, 0.44, 0.04);
        p.dot(0.63, 0.44, 0.04);
        p.curve(0.37, 0.67, 0.50, 0.56, 0.63, 0.67);
        p.drop(0.66, 0.50, 0.09);
      case 1:
        // Sobbing: shut eyes, two streams, open mouth.
        p.curve(0.30, 0.41, 0.36, 0.47, 0.42, 0.41);
        p.curve(0.58, 0.41, 0.64, 0.47, 0.70, 0.41);
        p.stream(0.34, 0.46, 0.74);
        p.stream(0.66, 0.46, 0.74);
        p.oval(0.50, 0.64, 0.09, 0.07);
      case 2:
        // Flat eyes under a little rain cloud.
        p.cloud(0.50, 0.22);
        p.line(0.31, 0.46, 0.42, 0.46);
        p.line(0.58, 0.46, 0.69, 0.46);
        p.curve(0.39, 0.67, 0.50, 0.60, 0.61, 0.67);
      default:
        // Downcast eyes, a small sigh, a drop of sweat.
        p.line(0.31, 0.42, 0.42, 0.44);
        p.line(0.58, 0.44, 0.69, 0.42);
        p.dot(0.37, 0.48, 0.035);
        p.dot(0.63, 0.48, 0.035);
        p.ring(0.50, 0.66, 0.045);
        p.drop(0.74, 0.30, 0.08);
    }
  }

  void _bored(_Pen p) {
    // Heavy lids, a flat wavy mouth, a slow sigh of zeds.
    p.line(0.30, 0.43, 0.43, 0.43);
    p.dot(0.37, 0.465, 0.035);
    p.line(0.57, 0.43, 0.70, 0.43);
    p.dot(0.63, 0.465, 0.035);
    p.wave(0.37, 0.64, 0.63);
    p.polyline(<double>[0.24, 0.24, 0.31, 0.24, 0.24, 0.31, 0.31, 0.31]);
  }

  @override
  bool shouldRepaint(covariant StickerPainter oldDelegate) =>
      oldDelegate.mood != mood ||
      oldDelegate.variant != variant ||
      oldDelegate.color != color;
}

/// Ink strokes and fills in the sticker's own unit square.
class _Pen {
  _Pen(this.canvas, this.s)
    : stroke = Paint()
        ..color = LudoColors.ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.5, s * 0.045)
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;

  final Canvas canvas;
  final double s;
  final Paint stroke;

  Offset _at(double x, double y) => Offset(s * x, s * y);

  void line(double x1, double y1, double x2, double y2, {Color? color}) {
    canvas.drawLine(
      _at(x1, y1),
      _at(x2, y2),
      color == null ? stroke : (Paint.from(stroke)..color = color),
    );
  }

  void curve(double x1, double y1, double cx, double cy, double x2, double y2) {
    canvas.drawPath(
      Path()
        ..moveTo(s * x1, s * y1)
        ..quadraticBezierTo(s * cx, s * cy, s * x2, s * y2),
      stroke,
    );
  }

  void polyline(List<double> xy) {
    final Path path = Path()..moveTo(s * xy[0], s * xy[1]);
    for (int i = 2; i + 1 < xy.length; i += 2) {
      path.lineTo(s * xy[i], s * xy[i + 1]);
    }
    canvas.drawPath(path, stroke);
  }

  void dot(double x, double y, double r) {
    canvas.drawCircle(_at(x, y), s * r, Paint()..color = LudoColors.ink);
  }

  void ring(double x, double y, double r) {
    canvas.drawCircle(_at(x, y), s * r, stroke);
  }

  void oval(double x, double y, double rx, double ry) {
    canvas.drawOval(
      Rect.fromCenter(center: _at(x, y), width: s * rx * 2, height: s * ry * 2),
      Paint()..color = LudoColors.ink,
    );
  }

  void fillRRect(double l, double t, double r, double b, Color color) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(s * l, s * t, s * r, s * b),
        Radius.circular(s * 0.04),
      ),
      Paint()..color = color,
    );
  }

  /// A filled lobe from ([xy] 0,1) round through (4,5) back to (2,3).
  void blob(List<double> xy, Color fill) {
    final Path path = Path()
      ..moveTo(s * xy[0], s * xy[1])
      ..lineTo(s * xy[2], s * xy[3])
      ..quadraticBezierTo(s * xy[4], s * xy[5], s * xy[0], s * xy[1])
      ..close();
    canvas.drawPath(path, Paint()..color = fill);
    canvas.drawPath(path, Paint.from(stroke)..strokeWidth = stroke.strokeWidth);
  }

  /// An open mouth from the left corner to the right, its lowest point at
  /// [bottom]: filled ink.
  void mouth(double x1, double y, double x2, double y2, double bottom) {
    final Path path = Path()
      ..moveTo(s * x1, s * y)
      ..lineTo(s * x2, s * y2)
      ..quadraticBezierTo(s * (x1 + x2) / 2, s * bottom, s * x1, s * y)
      ..close();
    canvas.drawPath(path, Paint()..color = LudoColors.ink);
  }

  /// A drop hanging from ([x], [y]), [h] tall.
  void drop(double x, double y, double h) {
    final Offset top = _at(x, y);
    final double w = s * h * 0.42;
    final double bottom = top.dy + s * h;
    final Path path = Path()
      ..moveTo(top.dx, top.dy)
      ..quadraticBezierTo(top.dx + w * 1.4, bottom - w * 0.2, top.dx, bottom)
      ..quadraticBezierTo(top.dx - w * 1.4, bottom - w * 0.2, top.dx, top.dy)
      ..close();
    canvas.drawPath(path, Paint()..color = _dropColor);
    canvas.drawPath(
      path,
      Paint.from(stroke)..strokeWidth = math.max(1, s * 0.02),
    );
  }

  /// A tear stream from under an eye down to [y2].
  void stream(double x, double y1, double y2) {
    final Rect r = Rect.fromLTRB(
      s * (x - 0.035),
      s * y1,
      s * (x + 0.035),
      s * y2,
    );
    final RRect rr = RRect.fromRectAndRadius(r, Radius.circular(s * 0.035));
    canvas.drawRRect(rr, Paint()..color = _dropColor);
    canvas.drawRRect(
      rr,
      Paint.from(stroke)..strokeWidth = math.max(1, s * 0.015),
    );
  }

  /// A small grey cloud centred on ([x], [y]) with two drops under it.
  void cloud(double x, double y) {
    final Paint fill = Paint()..color = _cloudColor;
    final Paint rim = Paint.from(stroke)..strokeWidth = math.max(1, s * 0.02);
    final Path path = Path()
      ..addOval(
        Rect.fromCircle(center: _at(x - 0.06, y + 0.01), radius: s * 0.05),
      )
      ..addOval(Rect.fromCircle(center: _at(x, y - 0.02), radius: s * 0.065))
      ..addOval(
        Rect.fromCircle(center: _at(x + 0.07, y + 0.01), radius: s * 0.05),
      );
    canvas.drawPath(path, rim);
    canvas.drawPath(path, fill);
    final Paint rain = Paint.from(stroke)
      ..color = _dropColor
      ..strokeWidth = math.max(1, s * 0.025);
    canvas.drawLine(_at(x - 0.04, y + 0.08), _at(x - 0.05, y + 0.12), rain);
    canvas.drawLine(_at(x + 0.04, y + 0.08), _at(x + 0.03, y + 0.12), rain);
  }

  /// A flat wavy mouth from [x1] to [x2] at [y].
  void wave(double x1, double y, double x2) {
    final double third = (x2 - x1) / 3;
    canvas.drawPath(
      Path()
        ..moveTo(s * x1, s * y)
        ..cubicTo(
          s * (x1 + third),
          s * (y - 0.04),
          s * (x1 + 2 * third),
          s * (y + 0.04),
          s * x2,
          s * y,
        ),
      stroke,
    );
  }
}
