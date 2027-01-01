// The board widget: draws the 15 by 15 grid and every seat's tokens on top
// of it. Every token's board-space cell comes from cellFor; every conversion
// of a cell into pixels goes through toView(cell, viewQuarters(mySeat)).
//
// Pure function of its arguments, same as the geometry underneath it: no
// network, no timers, no clock, no game rules beyond the coordinate mapping.
// That is what lets a room screen, a screenshot test and a plain widget test
// all render the exact same board from the exact same tokens map.
//
// C-223 adds the play surface itself: my own tokens are tappable on the
// board (`mySeat`, `legal`, `autoMoveToken`, `onTokenTap`,
// `onIllegalTokenTap`). A call that passes only `tokens` and `seatsInPlay`
// still draws exactly what it always drew and nothing on it is tappable --
// that is the spectator view, and it is also what the finished-game board
// uses, since a board nobody can move on has nothing to tap.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart' show Colors, Icons;
import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';

import '../l10n/gen/app_localizations.dart';
import 'board_effects.dart';
import 'board_geometry.dart';
import 'capture_gloat.dart';
import 'country_flag.dart';
import 'landing_marks.dart';
import 'move_hint.dart';
import 'refusal_mark.dart';
import 'safe_cue.dart';
import 'seat_die.dart';
import 'seat_mark.dart';
import 'theme.dart';
import 'token_face_picker.dart';

export 'board_geometry.dart';

/// How long the drawn token dwells on each square of a travel step, contract
/// C-252 rule 5. [kTokenStepDurationReduced] is the same dwell under
/// `MediaQuery.disableAnimationsOf`: shorter, never skipped, same order.
const Duration kTokenStepDuration = Duration(milliseconds: 140);
const Duration kTokenStepDurationReduced = Duration(milliseconds: 40);

/// How long a captured token's straight flight home takes, contract C-252
/// rule 5, and its reduced-motion counterpart.
const Duration kCaptureFlightDuration = Duration(milliseconds: 360);
const Duration kCaptureFlightDurationReduced = Duration(milliseconds: 120);

/// Contract C-417 D2: the one constant the unique-legal hold counts from,
/// shared by the countdown arc drawn here and by game_screen.dart's own
/// hold timer, so the arc reaching empty and the held move actually being
/// sent coincide within a frame rather than drifting apart as two
/// separately-declared 1500s.
const Duration kAutoMoveHold = Duration(milliseconds: 1500);

/// The four entry squares among [safeTrackSquares], absolute indices, each
/// one seat's own starting square (RULES.md 1.2, contract C-241 rule 2):
/// seat 0 enters at 0, seat 1 at 13, seat 2 at 26, seat 3 at 39. These are
/// the four stars painted in paper rather than ink.
const Set<int> _entrySquares = <int>{0, 13, 26, 39};

/// The 48dp minimum touch target a token's hit box uses, whichever of that
/// or the token's own drawn size is larger. One place for the 48, so the
/// tap handler, the Semantics hit box and the C-248 chip-placement check
/// below can never disagree about where a token is actually tappable.
double _tokenHitSize(double tokenSize) => math.max(48.0, tokenSize);

/// C-641: the body of a token as a raised piece lit from above, built from
/// four flat fills and no shader. A darker base disc fills the whole token; a
/// body disc in the seat colour sits a little above the middle and leaves a
/// darker crescent along the bottom edge; a lighter oval near the top is the
/// highlight; the ink border goes on last, over the rim. There is no gradient,
/// no blur, no shadow and no layer in this paint on purpose: a shader drawn
/// inside the dimmed table's offscreen layer hangs the host's software
/// renderer on the CI emulator, and flat fills are also what a cheap phone's
/// GPU prefers. Light comes from above in every locale, so nothing here is
/// mirrored. The geometry is fractions of the drawn diameter, y down from the
/// disc centre.
class _TokenBodyPainter extends CustomPainter {
  const _TokenBodyPainter({required this.seat});

  final Color seat;

  @override
  void paint(Canvas canvas, Size size) {
    final double d = math.min(size.width, size.height);
    final Offset c = size.center(Offset.zero);
    final Color lighter = Color.lerp(seat, Colors.white, 0.35)!;
    final Color darker = Color.lerp(seat, Colors.black, 0.22)!;
    canvas.drawCircle(c, d * 0.50, Paint()..color = darker);
    canvas.drawCircle(
      c.translate(0, d * -0.06),
      d * 0.40,
      Paint()..color = seat,
    );
    canvas.drawOval(
      Rect.fromCenter(
        center: c.translate(0, d * -0.30),
        width: d * 0.44,
        height: d * 0.20,
      ),
      Paint()..color = lighter,
    );
  }

  @override
  bool shouldRepaint(_TokenBodyPainter old) => old.seat != seat;
}

/// The ink edge of a token, the same circle border the flat disc had. It is
/// the foreground of the token's [DecoratedBox] so it lands over the fills
/// [_TokenBodyPainter] draws underneath.
BoxDecoration _tokenBorderDecoration(double diameter) {
  return BoxDecoration(
    shape: BoxShape.circle,
    border: Border.all(
      color: LudoColors.ink.withValues(alpha: 0.55),
      width: math.max(1, diameter * 0.06),
    ),
  );
}

/// Rank of [seat] relative to the viewer. My seat is 0, then the seats
/// after it around the table. A spectator (`mySeat` null) ranks a seat as
/// itself. Same expression the token Semantics sort key uses.
int _seatRank(int seat, int? mySeat) =>
    mySeat == null ? seat : (seat - mySeat) % 4;

/// One token standing on a cell, truth progress included so a shared-track
/// check can tell a main-track square from a yard, home or finished one.
class _TokenOccupant {
  const _TokenOccupant({
    required this.seat,
    required this.tokenIndex,
    required this.progress,
  });

  final int seat;
  final int tokenIndex;
  final int progress;
}

/// Centre and diameter of one drawn token, in view pixels.
class _TokenLayout {
  const _TokenLayout({required this.center, required this.size});

  final Offset center;
  final double size;
}

/// The four centres used when a shared cell holds four tokens or fewer,
/// in occupant order: top-left, top-right, bottom-left, bottom-right, in
/// view space. Multiplied by `cellSize * 0.22` and added to the cell centre.
const List<(int, int)> _sharedQuad = <(int, int)>[
  (-1, -1),
  (1, -1),
  (-1, 1),
  (1, 1),
];

/// Occupants of [cell] (board space), each token's position read through
/// [progressOf] -- truth (`tokens[seat]![tokenIndex]`) by default, or
/// contract C-408 decision 3's drawn position when the caller passes one:
/// a token still travelling toward [cell] (its own [progressOf] not yet
/// equal to the square it is crossing) is not an occupant of it yet, and a
/// token already drawn there (even if truth has since moved it on) still
/// is. A token [isCrossing] reports true for is on an intermediate step of
/// the walk being played: it is not an occupant of the square it is passing
/// over, wherever [progressOf] draws it. Other seats first, by [_seatRank]
/// ascending, then the viewer's seat; within a seat by token index
/// ascending. A spectator has no seat of their own, so the whole list is
/// rank order.
List<_TokenOccupant> _occupantsOnCell({
  required BoardCell cell,
  required Map<int, List<int>> tokens,
  required List<int> seatsInPlay,
  required int? mySeat,
  int Function(int seat, int tokenIndex)? progressOf,
  bool Function(int seat, int tokenIndex)? isCrossing,
}) {
  final int Function(int seat, int tokenIndex) resolvedProgressOf =
      progressOf ?? ((int seat, int tokenIndex) => tokens[seat]![tokenIndex]);
  final List<_TokenOccupant> occupants = <_TokenOccupant>[];
  for (final int seat in seatsInPlay) {
    for (var tokenIndex = 0; tokenIndex < 4; tokenIndex++) {
      if (isCrossing != null && isCrossing(seat, tokenIndex)) {
        continue;
      }
      final int progress = resolvedProgressOf(seat, tokenIndex);
      if (cellFor(seat: seat, progress: progress, tokenIndex: tokenIndex) !=
          cell) {
        continue;
      }
      occupants.add(
        _TokenOccupant(seat: seat, tokenIndex: tokenIndex, progress: progress),
      );
    }
  }
  occupants.sort((_TokenOccupant a, _TokenOccupant b) {
    final bool aMine = mySeat != null && a.seat == mySeat;
    final bool bMine = mySeat != null && b.seat == mySeat;
    if (aMine != bMine) {
      return aMine ? 1 : -1;
    }
    final int rank = _seatRank(
      a.seat,
      mySeat,
    ).compareTo(_seatRank(b.seat, mySeat));
    if (rank != 0) {
      return rank;
    }
    return a.tokenIndex.compareTo(b.tokenIndex);
  });
  return occupants;
}

/// A main-track cell with tokens of two or more seats. Yard, home-column
/// and finished cells are not this, even where two seats happen to share
/// a coordinate: C-386's slots are only for the shared track.
bool _isSharedTrack(List<_TokenOccupant> occupants) {
  if (occupants.length < 2) {
    return false;
  }
  final Set<int> seats = <int>{};
  for (final _TokenOccupant occupant in occupants) {
    if (occupant.progress < 0 || occupant.progress > 51) {
      return false;
    }
    seats.add(occupant.seat);
  }
  return seats.length >= 2;
}

/// The fill of a seat's finished-count badge: the seat's colour halfway to
/// the ink, so the near-white numeral on it holds at least 3:1 on all four
/// seat colours (the yellow is the tightest, 4.4:1).
Color _finishedCountFill(int seat) =>
    Color.lerp(LudoColors.seats[seat], LudoColors.ink, 0.5)!;

/// The side of the centre block [seat]'s home column enters from, as a unit
/// step in view coordinates: cell 56 of the column, seen after [toView], lies
/// beyond the block on the left (-1, 0), right (1, 0), top (0, -1) or bottom
/// (0, 1). The regions, the finished stack and its count all read this one
/// answer, so a token can only rest where the colour is painted.
(int, int) _centreEntry(int seat, int quarters) {
  final BoardCell last = toView(cellFor(seat: seat, progress: 56), quarters);
  final int dx = last.col - 7;
  final int dy = last.row - 7;
  if (dx.abs() > dy.abs()) {
    return (dx < 0 ? -1 : 1, 0);
  }
  return (0, dy < 0 ? -1 : 1);
}

/// Snaps a coordinate that float noise left within a hair of the block's near
/// edge, middle or far edge back onto it, so a ray that ends exactly on a
/// corner or a side middle yields the exact point.
double _snapCentre(double value, double cellSize) {
  final double tolerance = cellSize * 1e-9;
  for (final double exact in <double>[
    6 * cellSize,
    7.5 * cellSize,
    9 * cellSize,
  ]) {
    if ((value - exact).abs() < tolerance) {
      return exact;
    }
  }
  return value;
}

/// Where the ray from the block's middle at [angle] (radians, screen axes,
/// y down) leaves the 3 by 3 block.
Offset _centreRayEnd(double angle, double cellSize) {
  final double dx = math.cos(angle);
  final double dy = math.sin(angle);
  final double reach = 1.5 * cellSize / math.max(dx.abs(), dy.abs());
  return Offset(
    _snapCentre(7.5 * cellSize + dx * reach, cellSize),
    _snapCentre(7.5 * cellSize + dy * reach, cellSize),
  );
}

double _turnAngle(double angle) {
  final double full = 2 * math.pi;
  final double wrapped = angle % full;
  return wrapped < 0 ? wrapped + full : wrapped;
}

/// The centre block's region for each seat in [seatsInPlay], in view
/// coordinates: a convex polygon, vertices in clockwise screen order, the
/// block's centre among them when more than one seat is in play.
///
/// The block is cells 6..9 on both axes. Each seat enters from the middle of
/// the side its home column touches (see [_centreEntry]). Sorted by the angle
/// of that direction, two consecutive seats are parted by the ray from the
/// block's middle at the angle halfway between their directions, so a seat's
/// region is the wedge from the ray before it to the ray after it. Four seats
/// give the four triangles, three give a quarter triangle opposite the empty
/// side and two wider regions beside it, two give halves, and a lone seat has
/// the whole block. A seat outside [seatsInPlay] has no region.
///
/// The board painter fills these and the finished-piece layout stands its
/// stack inside them, so a piece can only rest on a colour that is drawn.
Map<int, List<Offset>> centreRegions({
  required List<int> seatsInPlay,
  required int quarters,
  required double cellSize,
}) {
  final double near = 6 * cellSize;
  final double far = 9 * cellSize;
  final List<Offset> corners = <Offset>[
    Offset(near, near),
    Offset(far, near),
    Offset(far, far),
    Offset(near, far),
  ];
  if (seatsInPlay.length == 1) {
    return <int, List<Offset>>{seatsInPlay.first: corners};
  }
  const List<double> cornerAngles = <double>[
    -3 * math.pi / 4,
    -math.pi / 4,
    math.pi / 4,
    3 * math.pi / 4,
  ];
  final List<(int, double)> entries = <(int, double)>[
    for (final int seat in seatsInPlay)
      () {
        final (int dx, int dy) = _centreEntry(seat, quarters);
        return (seat, math.atan2(dy.toDouble(), dx.toDouble()));
      }(),
  ]..sort(((int, double) a, (int, double) b) => a.$2.compareTo(b.$2));
  final int count = entries.length;
  final Offset centre = Offset(7.5 * cellSize, 7.5 * cellSize);
  const double eps = 1e-9;
  final Map<int, List<Offset>> regions = <int, List<Offset>>{};
  for (var i = 0; i < count; i++) {
    final double angle = entries[i].$2;
    final double before = _turnAngle(
      angle - entries[(i + count - 1) % count].$2,
    );
    final double after = _turnAngle(entries[(i + 1) % count].$2 - angle);
    final double start = angle - before / 2;
    final double width = (before + after) / 2;
    final List<(double, Offset)> between = <(double, Offset)>[
      for (var c = 0; c < 4; c++)
        if (_turnAngle(cornerAngles[c] - start) > eps &&
            _turnAngle(cornerAngles[c] - start) < width - eps)
          (_turnAngle(cornerAngles[c] - start), corners[c]),
    ]..sort(((double, Offset) a, (double, Offset) b) => a.$1.compareTo(b.$1));
    regions[entries[i].$1] = <Offset>[
      centre,
      _centreRayEnd(start, cellSize),
      for (final (double, Offset) corner in between) corner.$2,
      _centreRayEnd(start + width, cellSize),
    ];
  }
  return regions;
}

/// The frame a seat's finished stack is laid out in: the base-side end `a`
/// (the end with the smaller coordinate), the unit step `along` the base from
/// it, and the unit step `inward` from the base towards the block's middle.
(Offset, Offset, Offset) _centreFrame(int seat, int quarters, double cellSize) {
  final double near = 6 * cellSize;
  final double far = 9 * cellSize;
  final (int dx, int dy) = _centreEntry(seat, quarters);
  if (dx != 0) {
    return (
      Offset(dx < 0 ? near : far, near),
      const Offset(0, 1),
      Offset(-dx.toDouble(), 0),
    );
  }
  return (
    Offset(near, dy < 0 ? near : far),
    const Offset(1, 0),
    Offset(0, -dy.toDouble()),
  );
}

/// Where the first finished disc of a seat rests, in cells: [_kStackBaseU]
/// along the base from its end, [_kStackBaseV] in from the base. Each next
/// disc is [_kStackStep] cells further in, towards the block's middle, so
/// the discs overlap and the rim of every one stays visible. A disc is
/// `cellSize * 0.55` across. Placed inside the quarter triangle every seat's
/// region contains (a region is never narrower than 90 degrees), with the
/// disc's full radius clear of its edges for four discs; the count badge
/// [_kCountU], [_kCountV] stands beside the stack in the same triangle.
const double _kStackBaseU = 1.2;
const double _kStackBaseV = 0.32;
const double _kStackStep = 0.14;
const double _kCountU = 1.855;
const double _kCountV = 0.36;
const double _kCountSize = 0.64;

Offset _centreSpot({
  required int seat,
  required int quarters,
  required double cellSize,
  required double u,
  required double v,
}) {
  final (Offset a, Offset along, Offset inward) = _centreFrame(
    seat,
    quarters,
    cellSize,
  );
  return a + along * (u * cellSize) + inward * (v * cellSize);
}

/// How many finished discs of [seat] sit before [tokenIndex] in its stack:
/// those with a lower token index at progress 57, by [progressOf] when given
/// (the drawn progress) and by [tokens] otherwise.
int _finishedRank({
  required int seat,
  required int tokenIndex,
  required Map<int, List<int>> tokens,
  int Function(int seat, int tokenIndex)? progressOf,
}) {
  var rank = 0;
  for (var i = 0; i < tokenIndex; i++) {
    final int? progress = progressOf != null
        ? progressOf(seat, i)
        : tokens[seat]?[i];
    if (progress == 57) {
      rank++;
    }
  }
  return rank;
}

bool _insideConvex(List<Offset> polygon, Offset point) {
  var positive = false;
  var negative = false;
  for (var i = 0; i < polygon.length; i++) {
    final Offset a = polygon[i];
    final Offset b = polygon[(i + 1) % polygon.length];
    final double cross =
        (b.dx - a.dx) * (point.dy - a.dy) - (b.dy - a.dy) * (point.dx - a.dx);
    if (cross > 1e-6) {
      positive = true;
    } else if (cross < -1e-6) {
      negative = true;
    }
  }
  return !(positive && negative);
}

/// Centre and diameter of finished token [tokenIndex] of [seat]: slot
/// [rank] of the seat's stack (see [_kStackBaseU]), whoever else is home.
_TokenLayout _finishedLayout({
  required int seat,
  required int rank,
  required double cellSize,
  required int quarters,
  required List<int> seatsInPlay,
}) {
  final Offset center = _centreSpot(
    seat: seat,
    quarters: quarters,
    cellSize: cellSize,
    u: _kStackBaseU,
    v: _kStackBaseV + rank * _kStackStep,
  );
  assert(() {
    if (!seatsInPlay.contains(seat) || seatsInPlay.length < 2) {
      return true;
    }
    final List<Offset>? region = centreRegions(
      seatsInPlay: seatsInPlay,
      quarters: quarters,
      cellSize: cellSize,
    )[seat];
    return region == null || _insideConvex(region, center);
  }(), 'a finished disc must rest inside its seat\'s centre region');
  return _TokenLayout(center: center, size: cellSize * 0.55);
}

/// Centre and diameter of token [tokenIndex] of [seat] drawn at [progress].
///
/// A token in the yard ([progress] -1) sits on the centre of its yard slot
/// cell, diameter `cellSize * 0.7`, with no fan: the slot is a marked well
/// and the token fills it.
///
/// A finished token ([progress] 57) rests in its seat's stack in the centre
/// whatever else is on the board: see [_finishedLayout].
///
/// One seat on any other cell keeps the old fan: diameter `cellSize * 0.7`,
/// offset `cellSize * 0.12`, x by even or odd index, y by index below 2.
/// That is a home-column cell and any main-track cell a single seat occupies.
///
/// Two or more seats on a main-track cell use the shared slots. Four or
/// fewer occupants: diameter `cellSize * 0.5`, centre at the cell centre
/// plus `(dx, dy) * cellSize * 0.22` for [_sharedQuad] in occupant order.
/// Five or more: diameter `cellSize * 0.36` on a 3 by 3 grid of step
/// `cellSize * 0.3`, row by row from the top-left of the grid. The grid is
/// centred on the cell, so slot 4 sits on the cell centre and the outer
/// slots stay inside the cell. Past nine occupants the count starts again
/// at slot 0, and two tokens may share a centre.
///
/// The offsets are applied after [toView], in view axes, so they do not
/// turn with the board and they do not mirror.
///
/// [tokens] is truth, read for occupancy through [progressOf] when the
/// caller passes one (contract C-408 decision 3; see [_occupantsOnCell]).
/// A token drawn at a [progress] it does not occupy (mid-step, or held on
/// its old square before the flight home) is not an occupant of that
/// cell, so it keeps the fan there. [isCrossing] marks the one token whose
/// drawn step is only a square it passes over (contract C-603): it is left
/// out of every occupant list, its own included.
_TokenLayout _tokenLayout({
  required int seat,
  required int tokenIndex,
  required int progress,
  required double cellSize,
  required int? mySeat,
  required Map<int, List<int>> tokens,
  required List<int> seatsInPlay,
  int Function(int seat, int tokenIndex)? progressOf,
  bool Function(int seat, int tokenIndex)? isCrossing,
}) {
  if (progress == 57) {
    return _finishedLayout(
      seat: seat,
      rank: _finishedRank(
        seat: seat,
        tokenIndex: tokenIndex,
        tokens: tokens,
        progressOf: progressOf,
      ),
      cellSize: cellSize,
      quarters: viewQuarters(mySeat),
      seatsInPlay: seatsInPlay,
    );
  }
  final BoardCell cell = cellFor(
    seat: seat,
    progress: progress,
    tokenIndex: tokenIndex,
  );
  final BoardCell viewCell = toView(cell, viewQuarters(mySeat));
  final List<_TokenOccupant> occupants = _occupantsOnCell(
    cell: cell,
    tokens: tokens,
    seatsInPlay: seatsInPlay,
    mySeat: mySeat,
    progressOf: progressOf,
    isCrossing: isCrossing,
  );

  var slot = -1;
  for (var i = 0; i < occupants.length; i++) {
    final _TokenOccupant occupant = occupants[i];
    if (occupant.seat == seat && occupant.tokenIndex == tokenIndex) {
      slot = i;
      break;
    }
  }

  if (slot < 0 || !_isSharedTrack(occupants)) {
    final double fan = progress == -1 ? 0 : cellSize * 0.12;
    final double fanDx = tokenIndex.isEven ? -fan : fan;
    final double fanDy = tokenIndex < 2 ? -fan : fan;
    return _TokenLayout(
      center: Offset(
        viewCell.col * cellSize + cellSize / 2 + fanDx,
        viewCell.row * cellSize + cellSize / 2 + fanDy,
      ),
      size: cellSize * 0.7,
    );
  }

  final Offset cellCenter = Offset(
    viewCell.col * cellSize + cellSize / 2,
    viewCell.row * cellSize + cellSize / 2,
  );
  if (occupants.length <= 4) {
    final (int sx, int sy) = _sharedQuad[slot];
    return _TokenLayout(
      center: Offset(
        cellCenter.dx + sx * cellSize * 0.22,
        cellCenter.dy + sy * cellSize * 0.22,
      ),
      size: cellSize * 0.5,
    );
  }

  final int gridSlot = slot % 9;
  final int col = gridSlot % 3;
  final int row = gridSlot ~/ 3;
  final double step = cellSize * 0.3;
  return _TokenLayout(
    center: Offset(
      cellCenter.dx + (col - 1) * step,
      cellCenter.dy + (row - 1) * step,
    ),
    size: cellSize * 0.36,
  );
}

/// The pixel rect [tokenIndex] of [seat] at [progress] gets as its tap
/// target. Same centre as the drawn disc, side [_tokenHitSize] of that
/// disc. Both come from [_tokenLayout], so the Semantics hit box and the
/// paint cannot land on different points.
Rect _tokenHitRect({
  required int seat,
  required int tokenIndex,
  required int progress,
  required double cellSize,
  required int? mySeat,
  required Map<int, List<int>> tokens,
  required List<int> seatsInPlay,
}) {
  final _TokenLayout layout = _tokenLayout(
    seat: seat,
    tokenIndex: tokenIndex,
    progress: progress,
    cellSize: cellSize,
    mySeat: mySeat,
    tokens: tokens,
    seatsInPlay: seatsInPlay,
  );
  final double hit = _tokenHitSize(layout.size);
  return Rect.fromCenter(center: layout.center, width: hit, height: hit);
}

/// The pixel rect [tokenIndex] of [seat] at [progress] paints as its
/// circle: the disc itself, not the enlarged [_tokenHitRect]. Same centre,
/// from [_tokenLayout]. The name-chip placement check reads this one.
Rect _tokenDrawnRect({
  required int seat,
  required int tokenIndex,
  required int progress,
  required double cellSize,
  required int? mySeat,
  required Map<int, List<int>> tokens,
  required List<int> seatsInPlay,
}) {
  final _TokenLayout layout = _tokenLayout(
    seat: seat,
    tokenIndex: tokenIndex,
    progress: progress,
    cellSize: cellSize,
    mySeat: mySeat,
    tokens: tokens,
    seatsInPlay: seatsInPlay,
  );
  return Rect.fromCenter(
    center: layout.center,
    width: layout.size,
    height: layout.size,
  );
}

/// Top-left cell and size of the axis-aligned block that [toView] maps
/// the [width] by [height] rectangle at ([col], [row]) onto after
/// [quarters] clockwise turns. A rotated rectangle's own top-left is not
/// in general [toView] of its pre-rotation top-left (the same reason
/// [yardQuadrantOrigin] is listed rather than generated).
({int col, int row, int width, int height}) _viewBlock({
  required int col,
  required int row,
  required int width,
  required int height,
  required int quarters,
}) {
  int minCol = col;
  int minRow = row;
  int maxCol = col;
  int maxRow = row;
  var first = true;
  for (final BoardCell corner in <BoardCell>[
    BoardCell(col, row),
    BoardCell(col + width - 1, row),
    BoardCell(col, row + height - 1),
    BoardCell(col + width - 1, row + height - 1),
  ]) {
    final BoardCell viewed = toView(corner, quarters);
    if (first) {
      minCol = viewed.col;
      minRow = viewed.row;
      maxCol = viewed.col;
      maxRow = viewed.row;
      first = false;
    } else {
      if (viewed.col < minCol) minCol = viewed.col;
      if (viewed.row < minRow) minRow = viewed.row;
      if (viewed.col > maxCol) maxCol = viewed.col;
      if (viewed.row > maxRow) maxRow = viewed.row;
    }
  }
  return (
    col: minCol,
    row: minRow,
    width: maxCol - minCol + 1,
    height: maxRow - minRow + 1,
  );
}

/// Same seats, same order -- [_BoardPainter.shouldRepaint]'s way of asking
/// whether [LudoBoard.seatsInPlay] actually changed without pulling in a
/// collection-equality package for one list.
bool _sameSeats(List<int> a, List<int> b) {
  if (a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

/// The quick message line that is up, as the board is told of it: the seat
/// that said it and the line's serial. A serial a seat's name chip has not
/// seen pops that chip once. The line itself is drawn by the game screen in
/// the header band. C-500 D6.
class BoardChatPop {
  const BoardChatPop({required this.seat, required this.serial});

  final int seat;
  final int serial;
}

/// X250: the smallest side of a seat control's target (doctrine P9).
const double _kSeatControlMin = 48;

/// A Ludo board: the static grid plus every token of every seat in
/// [seatsInPlay], each placed by [cellFor] then [toView].
///
/// This widget does not decide whose turn it is, does not know a game rule
/// beyond the coordinate mapping in board_geometry.dart and the legality
/// [legal] itself hands it, and renders exactly what it is given, including
/// a position the caller drew optimistically that the server later
/// contradicts.
class LudoBoard extends StatefulWidget {
  LudoBoard({
    super.key,
    required this.tokens,
    this.seatsInPlay = const [0, 1, 2, 3],
    this.mySeat,
    this.interactive = true,
    this.legal = const <int>{},
    this.autoMoveToken,
    this.sentToken,
    this.onTokenTap,
    this.onIllegalTokenTap,
    this.seatNames,
    this.youLabel,
    this.turnSeat,
    this.onTokenStep,
    this.onMoveLanded,
    this.onTravelReset,
    this.overlay,
    this.safeCue,
    this.facePick,
    this.seatDice = const <SeatDie>[],
    this.seatRecord,
    this.gloat,
    this.hint,
    this.hintNamesFace = false,
    this.chatPop,
    this.awaySeats = const <int, String>{},
    this.retiredSeats = const <int>{},
    this.seatPlaces = const <int, int>{},
    this.onAwayTap,
    this.awayTapSeats = const <int>{},
    this.onNameTap,
    this.nameTapSeats = const <int>{},
    this.computerSeats = const <int>{},
    this.seatCountries = const <int, String>{},
    this.seatEdgeControls = const <int, Widget>{},
    this.seatInnerControls = const <int, Widget>{},
  }) : assert(
         seatsInPlay.length >= 2 && seatsInPlay.length <= 4,
         'seatsInPlay must have 2, 3 or 4 entries',
       ),
       assert(
         seatsInPlay.toSet().length == seatsInPlay.length,
         'seatsInPlay must not repeat a seat',
       ),
       assert(
         seatsInPlay.every((seat) => seat >= 0 && seat <= 3),
         'seatsInPlay entries must be 0..3',
       ),
       assert(
         seatsInPlay.every((seat) {
           final progresses = tokens[seat];
           if (progresses == null || progresses.length != 4) return false;
           return progresses.every((p) => p >= -1 && p <= 57);
         }),
         'every seat in seatsInPlay needs a tokens entry of exactly 4 '
         'progresses, each -1..57',
       );

  /// tokens[seat] is that seat's four progresses, in token index order.
  /// Every seat in [seatsInPlay] must have an entry. Length 4 each.
  final Map<int, List<int>> tokens;

  /// Which seats are playing. 2, 3 or 4 entries, each 0..3.
  final List<int> seatsInPlay;

  /// The seat this board is tappable for. Null is the spectator view:
  /// nothing on the board responds to a tap.
  final int? mySeat;

  /// Whether the board is a play surface at all. True, the default, draws
  /// and behaves exactly as it always has for [mySeat]: hit targets, tap
  /// handling, the legal ring, the shake. False draws the same board (same
  /// [mySeat], same rotation, same "You" tag) with none of that: no
  /// `board-token-hit-*` widget for any token, [_handleTapUp] a no-op, and
  /// nothing ever shakes. The finished board uses this -- a game that is
  /// over has nothing to tap.
  final bool interactive;

  /// Token indices of [mySeat] that may move right now. Ignored for any
  /// other seat's tokens, which are never tappable regardless.
  final Set<int> legal;

  /// The token index (of [mySeat]) glowing for the unique-legal hold, or
  /// null when no hold is pending.
  final int? autoMoveToken;

  /// C-422 D4: the token index (of [mySeat]) the screen just sent a move
  /// for, or null when no move is in flight. While this is non-null and
  /// [interactive] is true, that token's disc is drawn lifted (keyed
  /// `board-token-lifted-<seat>-<token>`) and no `board-legal-ring-*`,
  /// `board-automove-glow-*` or `board-automove-arc-*` is built for any of
  /// [mySeat]'s tokens. The lift changes neither layout nor hit target:
  /// `board-token-hit-*` stays the rect it always was. Null, the default,
  /// draws exactly what the board drew before this contract.
  final int? sentToken;

  /// A legal tap, already resolved for stacks: the lowest legal index on
  /// the cell tapped.
  final void Function(int token)? onTokenTap;

  /// A tap on one of [mySeat]'s tokens that is not in [legal]. The board
  /// shakes that token itself; this is only the notification hook for
  /// whatever else wants to know (a later order's feedback service).
  final void Function(int token)? onIllegalTokenTap;

  /// Display name of every seat that has one, keyed by seat. Null (the
  /// default) draws exactly what the board drew before this: no name chip
  /// at all. A seat in [seatsInPlay] with no entry here stays bare too; the
  /// screen decides who gets named, this widget only draws what it is told.
  /// C-248 rule 1.
  final Map<int, String>? seatNames;

  /// The word that tags [mySeat]'s own name chip ("You" / "أنت"), shown
  /// only when this is non-null and [seatNames] has an entry for [mySeat].
  /// Null draws no tag at all, the default. C-248 rule 2.
  final String? youLabel;

  /// The seat whose yard carries the soft turn glow right now, or null for
  /// none -- the default, which draws no glow, same as today. Ignored for a
  /// seat outside [seatsInPlay]. C-248 rule 3.
  final int? turnSeat;

  /// Called once each time a travelling token's drawn position arrives on a
  /// square, contract C-252 rule 7: `(seat, token)`, never for the captured
  /// token's flight home. Null by default, which plays every travel exactly
  /// as it plays today, with nothing to call. A later order wires this to
  /// the feedback service; this widget only ever calls it, never decides
  /// what it means.
  final void Function(int seat, int token)? onTokenStep;

  /// Called once as the mover's final step lands, contract C-268 rule 1:
  /// `(seat, token)`, before any capture flight starts, never for a
  /// captured token's flight. Null by default.
  final void Function(int seat, int token)? onMoveLanded;

  /// Called every time [_snapToTruth] runs, contract C-268 rule 2. Null by
  /// default.
  final VoidCallback? onTravelReset;

  /// Drawn above the tokens, inside the board square. Null draws nothing.
  /// The thrown die (C-377) lives here so it sits in the board's rect and
  /// never changes the board's own size. The caller owns its motion.
  final Widget? overlay;

  /// The safe-landing pill, or null when none is showing. Placed on the
  /// mover's destination cell. The screen owns when it appears and when
  /// it leaves; this widget only anchors it. C-384.
  final SafeCue? safeCue;

  /// C-462 D5: the face picker on one of [mySeat]'s tokens, or null when
  /// none is open. Null adds nothing, so a board built without it draws
  /// exactly what it drew before.
  final TokenFacePick? facePick;

  /// One die per other seat in play, centred on that seat's yard. Empty,
  /// the default, draws none, so a board built without it is unchanged.
  /// C-465 D2.
  final List<SeatDie> seatDice;

  /// Another seat's roll record, drawn in that seat's yard. Null, the
  /// default, draws none. C-465 D4.
  final SeatRollRecord? seatRecord;

  /// The capture gloat, or null when none is showing. Null, the default,
  /// adds nothing, so a board built without it draws exactly what it drew
  /// before. C-468 D5.
  final BoardGloat? gloat;

  /// The token and face to mark, or null. Null, the default, adds nothing,
  /// so a board built without it draws exactly what it drew before
  /// (C-471 D4).
  final MoveHint? hint;

  /// When true and [hint] is non-null, the marker carries [MoveHint.face]
  /// and the token's semantics use the face suffix. The screen sets this
  /// when D1's candidates hold more than one face (C-471 D4). Default
  /// false draws the marker with no numeral.
  final bool hintNamesFace;

  /// The quick message line that is up, as the seat that said it and its
  /// serial. A serial this board has not seen pops that seat's name chip once;
  /// the line itself is drawn in the header band, never here. Null, the
  /// default, pops nothing. C-500 D6.
  final BoardChatPop? chatPop;

  /// Seats whose phone has dropped, seat -> the spoken line for that seat. A
  /// seat in here that has a name chip gets an away mark after its name, the
  /// whole chip drawn faded, and the chip says the line to TalkBack instead
  /// of the bare name. Empty, the default, draws exactly what the board drew
  /// before. C-597 D1, D2.
  final Map<int, String> awaySeats;

  /// Seats the server took out of the game (PROTOCOL 28 rule 4). Their
  /// tokens draw at the yard-fade opacity and their name chip carries an X
  /// mark (`board-seat-out-<seat>`). Empty, the default, draws nothing new.
  final Set<int> retiredSeats;

  /// Seat -> finishing place (1 based) for the seats that have brought their
  /// fourth token home while the game goes on. Each gets a gold place disc
  /// on its name chip (`board-seat-place-<seat>`). Empty draws none.
  final Map<int, int> seatPlaces;

  /// Host only: a tap on an away seat's mark. When set, that mark is a
  /// 48 dp tap target (`board-seat-away-<seat>`) and the chip takes taps on
  /// it; null leaves the mark a plain icon.
  final void Function(int seat)? onAwayTap;

  /// Which of the [awaySeats] [onAwayTap] applies to. A seat outside it keeps
  /// its plain mark.
  final Set<int> awayTapSeats;

  /// Host only (C-708): a tap on a seat's name chip. When set, each seat in
  /// [nameTapSeats] gets a tap target of at least 48 dp over its chip
  /// (`board-seat-name-<seat>` is the chip it covers); null, or a seat
  /// outside the set, leaves the chip untouchable as before. An away mark's
  /// own target sits above it and keeps [onAwayTap].
  final void Function(int seat)? onNameTap;

  /// Which seats [onNameTap] applies to.
  final Set<int> nameTapSeats;

  /// C-708 (doctrine P3): the seats a computer plays. Their name chips carry
  /// the robot mark beside the name, with its spoken words, so a computer is
  /// never taken for a person. The name gives up room before the mark does.
  final Set<int> computerSeats;

  /// X227: each seat's country code (two upper case letters) where the
  /// server sent one. A seat without an entry, or with a code that is not two
  /// letters, shows no flag and gives up no room.
  final Map<int, String> seatCountries;

  /// X250 (order 766): one control per seat, drawn in the free two by two
  /// cells of that seat's viewed yard on the board-edge side, on a target
  /// of at least 48 dp. The per-player mute lives here. Seats outside
  /// [seatsInPlay] are ignored.
  final Map<int, Widget> seatEdgeControls;

  /// X250: the same, on the yard's inner side, for "Allow X".
  final Map<int, Widget> seatInnerControls;

  @override
  State<LudoBoard> createState() => _LudoBoardState();
}

/// One positioned child of [_SeatPieceLayer]. [id] is stable for a seat
/// so the layout can keep that child when the others appear. C-465 D2, D4.
class _SeatPiece {
  const _SeatPiece({required this.id, required this.rect, required this.child});

  final Object id;
  final Rect rect;
  final Widget child;
}

/// Holds every seat die and the on-board record in one child of the board
/// stack, so a piece appearing does not move the thrown-die overlay onto
/// a new element and start its tumble over (C-465 D3).
class _SeatPieceLayer extends StatelessWidget {
  const _SeatPieceLayer({required this.pieces});

  final List<_SeatPiece> pieces;

  @override
  Widget build(BuildContext context) {
    return CustomMultiChildLayout(
      delegate: _SeatPieceDelegate(pieces),
      children: <Widget>[
        for (final _SeatPiece piece in pieces)
          LayoutId(id: piece.id, child: piece.child),
      ],
    );
  }
}

class _SeatPieceDelegate extends MultiChildLayoutDelegate {
  _SeatPieceDelegate(this.pieces);

  final List<_SeatPiece> pieces;

  @override
  void performLayout(Size size) {
    for (final _SeatPiece piece in pieces) {
      layoutChild(piece.id, BoxConstraints.tight(piece.rect.size));
      positionChild(piece.id, piece.rect.topLeft);
    }
  }

  @override
  bool shouldRelayout(covariant _SeatPieceDelegate oldDelegate) {
    if (oldDelegate.pieces.length != pieces.length) {
      return true;
    }
    for (var i = 0; i < pieces.length; i++) {
      if (oldDelegate.pieces[i].id != pieces[i].id ||
          oldDelegate.pieces[i].rect != pieces[i].rect) {
        return true;
      }
    }
    return false;
  }
}

class _LudoBoardState extends State<LudoBoard> {
  int? _shakingToken;
  Timer? _shakeTimer;

  // Travel (contract C-252). `_override` holds, keyed by "seat-token", the
  // progress the drawn token is actually showing right now whenever that
  // differs from truth (`widget.tokens`): the mover mid-step, or a captured
  // token held on its old square before it flies. A pair with no entry here
  // draws straight from truth, same as before this contract -- that is also
  // the whole of what a board built once and never updated does, since
  // nothing ever populates this map without a tokens change to react to.
  final Map<String, int> _override = <String, int>{};

  // The move currently stepping, the steps still to play after it (FIFO,
  // nothing ever dropped from it except by a snap), which step of the
  // current move comes next, and the captured token (if any) currently
  // flying home. At most one of each at a time; rule 6's queue is exactly
  // this list.
  _Move? _playingMove;
  int _playingStepIndex = 0;
  final List<_Move> _queue = <_Move>[];
  _FlyingCapture? _flying;
  Timer? _stepTimer;

  // Contract C-577. Pure decoration, never read by the travel timeline above:
  // `_bursts` holds, keyed "seat-token", the restart counter of each home
  // burst still showing; `_flashLinger` holds the captured tokens of mine
  // whose red ring is still fading after their disc landed in the yard.
  final Map<String, int> _bursts = <String, int>{};
  final Set<String> _flashLinger = <String>{};
  int _burstSerial = 0;

  // In-game visual effects (board_effects.dart). Pure decoration, cleared on
  // snap and never blocking travel or taps.
  int _effectSerial = 0;
  final Map<String, _CaptureImpactMark> _captureShockwaves =
      <String, _CaptureImpactMark>{};
  final Map<String, int> _captureRecoils = <String, int>{};
  final Map<String, int> _yardBumps = <String, int>{};
  final Map<String, int> _yardLaunches = <String, int>{};
  final Map<String, int> _homeCrowns = <String, int>{};
  final Map<int, int> _homeCountTicks = <int, int>{};

  @override
  void dispose() {
    _shakeTimer?.cancel();
    _stepTimer?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant LudoBoard oldWidget) {
    super.didUpdateWidget(oldWidget);
    _reactToTokensChange(oldWidget);
  }

  /// Contract C-252 rule 2: classify what changed between the previous
  /// build's `tokens` and this one's, then either start (or queue) the one
  /// move it describes, or -- for anything else, including a changed
  /// [LudoBoard.seatsInPlay] -- drop every pending step and let truth draw
  /// itself with no animation. Mutates state directly rather than calling
  /// `setState`: the framework always builds this element again right after
  /// `didUpdateWidget` returns, so there is nothing to schedule.
  void _reactToTokensChange(LudoBoard oldWidget) {
    if (!_sameSeats(oldWidget.seatsInPlay, widget.seatsInPlay)) {
      _snapToTruth();
      return;
    }

    final List<_TokenDiff> diffs = <_TokenDiff>[];
    for (final int seat in widget.seatsInPlay) {
      final List<int> oldProgresses = oldWidget.tokens[seat]!;
      final List<int> newProgresses = widget.tokens[seat]!;
      for (var token = 0; token < 4; token++) {
        final int oldP = oldProgresses[token];
        final int newP = newProgresses[token];
        if (oldP != newP) {
          diffs.add(
            _TokenDiff(seat: seat, token: token, oldP: oldP, newP: newP),
          );
        }
      }
    }
    if (diffs.isEmpty) {
      return;
    }

    // C-742: a diff that is only one token going home from a square is a
    // capture whose mover is already drawn on its landing (the screen walked
    // it at the tap). It flies once the move now playing, and every move
    // queued before it, have landed.
    if (diffs.length == 1 &&
        diffs.single.oldP >= 0 &&
        diffs.single.newP == -1 &&
        diffs.single.seat != widget.mySeat) {
      final _TokenDiff victim = diffs.single;
      _enqueueOrStart(
        _Move(
          seat: victim.seat,
          token: victim.token,
          oldProgress: victim.oldP,
          newProgress: -1,
          capturedSeat: victim.seat,
          capturedToken: victim.token,
          capturedOldProgress: victim.oldP,
          captureOnly: true,
        ),
      );
      return;
    }

    final List<_TokenDiff> moverDiffs = diffs
        .where(
          (d) =>
              (d.oldP == -1 && d.newP == 0) ||
              (d.oldP >= 0 && d.newP - d.oldP >= 1 && d.newP - d.oldP <= 6),
        )
        .toList();
    if (moverDiffs.length != 1) {
      _snapToTruth();
      return;
    }
    final _TokenDiff mover = moverDiffs.single;

    final List<_TokenDiff> rest = diffs.where((d) => d != mover).toList();
    _TokenDiff? capture;
    if (rest.length == 1) {
      final _TokenDiff candidate = rest.single;
      if (candidate.seat != mover.seat &&
          candidate.oldP >= 0 &&
          candidate.newP == -1) {
        capture = candidate;
      }
    }
    final bool restIsOnlyTheCapture =
        rest.isEmpty || (rest.length == 1 && capture != null);
    if (!restIsOnlyTheCapture) {
      _snapToTruth();
      return;
    }

    _enqueueOrStart(
      _Move(
        seat: mover.seat,
        token: mover.token,
        oldProgress: mover.oldP,
        newProgress: mover.newP,
        capturedSeat: capture?.seat,
        capturedToken: capture?.token,
        capturedOldProgress: capture?.oldP,
      ),
    );
  }

  /// Drops every step still waiting and every timer that would have played
  /// them, and clears the override so the very next build draws straight
  /// from truth -- contract C-252 rule 2's "the board snaps to the truth".
  void _snapToTruth() {
    _stepTimer?.cancel();
    _stepTimer = null;
    _playingMove = null;
    _playingStepIndex = 0;
    _queue.clear();
    _override.clear();
    _flying = null;
    _bursts.clear();
    _flashLinger.clear();
    _captureShockwaves.clear();
    _captureRecoils.clear();
    _yardBumps.clear();
    _yardLaunches.clear();
    _homeCrowns.clear();
    _homeCountTicks.clear();
    widget.onTravelReset?.call();
  }

  /// Holds [move]'s mover (and its captured token, if any) on their old
  /// square by overriding the drawn progress to it -- true the instant this
  /// runs, whether or not stepping starts immediately -- then either starts
  /// stepping now (nothing else is playing) or joins the queue behind
  /// whatever is, contract C-252 rule 6.
  void _enqueueOrStart(_Move move) {
    _override[_key(move.seat, move.token)] = move.oldProgress;
    if (move.capturedSeat != null) {
      _override[_key(move.capturedSeat!, move.capturedToken!)] =
          move.capturedOldProgress!;
    }
    if (_playingMove == null) {
      _playingMove = move;
      _playingStepIndex = 0;
      _beginMove(move);
    } else {
      _queue.add(move);
    }
  }

  /// Starts [move] as the one playing: its steps, or, for a capture with no
  /// mover of its own (C-742), the flight home straight away.
  void _beginMove(_Move move) {
    if (move.captureOnly) {
      _startFlight(move);
    } else {
      _scheduleNextStep();
    }
  }

  /// Contract C-252 rule 3: every progress from `old + 1` to `new`, in
  /// order, or -- leaving the yard -- the single square of progress 0.
  static List<int> _pathFor(_Move move) {
    if (move.oldProgress == -1) {
      return const <int>[0];
    }
    return <int>[
      for (var p = move.oldProgress + 1; p <= move.newProgress; p++) p,
    ];
  }

  /// Schedules the next step of [_playingMove]. The duration is read fresh
  /// at this call rather than fixed for the whole move, which is what makes
  /// rule 6's half-duration apply only to steps that have not started yet:
  /// a step already ticking keeps whatever duration it was given when it
  /// was scheduled, and only the ones scheduled after another move joined
  /// the queue see [_queue] non-empty here.
  void _scheduleNextStep() {
    final _Move? move = _playingMove;
    if (move == null) {
      return;
    }
    final bool reduced = MediaQuery.disableAnimationsOf(context);
    final Duration base = reduced
        ? kTokenStepDurationReduced
        : kTokenStepDuration;
    final Duration stepDuration = _queue.any((_Move m) => !m.captureOnly)
        ? Duration(microseconds: base.inMicroseconds ~/ 2)
        : base;
    _stepTimer = Timer(stepDuration, () => _onStepElapsed(move));
  }

  void _onStepElapsed(_Move move) {
    if (!mounted || _playingMove != move) {
      return;
    }
    final List<int> path = _pathFor(move);
    final int step = path[_playingStepIndex];
    setState(() {
      _override[_key(move.seat, move.token)] = step;
    });
    widget.onTokenStep?.call(move.seat, move.token);
    _playingStepIndex++;
    if (_playingStepIndex < path.length) {
      _scheduleNextStep();
    } else {
      _stepTimer = null;
      _onMoveArrived(move);
    }
  }

  /// The mover's last step has landed. Its override already holds
  /// [_Move.newProgress] (the final step's own `setState` put it there)
  /// and is deliberately left alone rather than cleared: contract C-408
  /// decision 6 -- when another move for the same token is already queued
  /// (truth jumped straight to that move's own destination the moment it
  /// was recognised, long before this leg's steps finished playing),
  /// clearing the override here would uncover that further-ahead truth for
  /// one frame before the queued move's first step pulls the disc back to
  /// where it actually continues from. Leaving the entry in place costs
  /// nothing when nothing is queued either: `widget.tokens` already holds
  /// this same value, so the override and the fallback agree, and whatever
  /// starts (or doesn't start) next either overwrites this entry on its own
  /// terms or clears the whole map outright ([_snapToTruth]). A captured
  /// token starts its flight home now, contract C-252 rule 4; a move with
  /// no capture is simply done, and the queue (if anything is waiting)
  /// moves on.
  void _onMoveArrived(_Move move) {
    widget.onMoveLanded?.call(move.seat, move.token);
    if (!mounted) {
      return;
    }
    final int? capturedSeat = move.capturedSeat;
    if (!move.captureOnly && move.oldProgress == -1 && move.newProgress == 0) {
      setState(() {
        _yardLaunches[_key(move.seat, move.token)] = ++_effectSerial;
      });
    }
    if (move.newProgress == 57) {
      // Contract C-577 rule 1: a real landing at home, whoever's token it is.
      setState(() {
        _bursts[_key(move.seat, move.token)] = ++_burstSerial;
        _homeCrowns[_key(move.seat, move.token)] = ++_effectSerial;
        _homeCountTicks[move.seat] = ++_effectSerial;
      });
    }
    if (capturedSeat != null) {
      _startFlight(move);
    } else {
      _finishPlaying();
    }
  }

  /// Sends [move]'s captured token home from the square it was held on.
  void _startFlight(_Move move) {
    final int capturedSeat = move.capturedSeat!;
    final int capturedToken = move.capturedToken!;
    final int fromProgress =
        _override.remove(_key(capturedSeat, capturedToken)) ??
        move.capturedOldProgress!;
    final BoardCell captureCell = cellFor(
      seat: capturedSeat,
      progress: fromProgress,
      tokenIndex: capturedToken,
    );
    // The capturer is the mover, or for a C-742 lone capture the token
    // already drawn on the struck square (mine first, since the screen walks
    // my own tap). No haptic here: the landing cues capturedOther and
    // capturedMe (C-268) already give the capturer's and the captured seat's
    // devices their own felt cue at this moment, and nobody else's.
    int? capturerSeat;
    int? capturerToken;
    if (!move.captureOnly) {
      capturerSeat = move.seat;
      capturerToken = move.token;
    } else {
      final int? mySeat = widget.mySeat;
      final List<int> candidates = <int>[
        ?mySeat,
        for (final int seat in widget.seatsInPlay)
          if (seat != mySeat && seat != capturedSeat) seat,
      ];
      search:
      for (final int seat in candidates) {
        final List<int>? tokens = widget.tokens[seat];
        if (tokens == null) {
          continue;
        }
        for (var i = 0; i < tokens.length; i++) {
          if (cellFor(seat: seat, progress: tokens[i], tokenIndex: i) ==
              captureCell) {
            capturerSeat = seat;
            capturerToken = i;
            break search;
          }
        }
      }
    }
    setState(() {
      // Rule 5: a ring still fading from an earlier capture of this same
      // token is replaced by the flight's own, never stacked beside it.
      _flashLinger.remove(_key(capturedSeat, capturedToken));
      if (capturerSeat != null && capturerToken != null) {
        final String capturerKey = _key(capturerSeat, capturerToken);
        _captureShockwaves[capturerKey] = _CaptureImpactMark(
          seat: capturerSeat,
          token: capturerToken,
          cell: captureCell,
          serial: ++_effectSerial,
        );
        _captureRecoils[capturerKey] = ++_effectSerial;
      }
      _flying = _FlyingCapture(
        seat: capturedSeat,
        token: capturedToken,
        fromProgress: fromProgress,
      );
    });
  }

  /// The captured token's flight landed: drop it, and move the queue on.
  /// Called by the [_CaptureFlight] widget itself, never by a timer this
  /// state owns -- the flight's own ticker lives and dies with that widget.
  void _handleCaptureArrived(int seat, int token) {
    if (!mounted) {
      return;
    }
    final _FlyingCapture? flying = _flying;
    if (flying != null && flying.seat == seat && flying.token == token) {
      setState(() {
        _flying = null;
        _yardBumps[_key(seat, token)] = ++_effectSerial;
        if (widget.mySeat == seat) {
          // Contract C-577 rule 2: the red ring outlives the flight.
          _flashLinger.add(_key(seat, token));
        }
      });
    }
    _finishPlaying();
  }

  /// [_playingMove] is fully done (its steps, and its capture's flight if it
  /// had one). Starts the next queued move, if any; its mover and captured
  /// token were already held on their old squares the moment it was
  /// queued, so starting it here changes no drawn position by itself.
  void _finishPlaying() {
    _playingMove = null;
    _playingStepIndex = 0;
    if (_queue.isNotEmpty) {
      _playingMove = _queue.removeAt(0);
      _playingStepIndex = 0;
      _beginMove(_playingMove!);
    }
  }

  static String _key(int seat, int token) => '$seat-$token';

  /// What the drawn token for (seat, token) actually shows right now: the
  /// override if travel or a pending capture put one there, truth
  /// otherwise. Contract C-252 rule 1 -- only this, and the pixel position
  /// built from it, ever differs from truth; the hit target, the ring and
  /// the Semantics identifier never read this.
  int _drawnProgress(int seat, int token) =>
      _override[_key(seat, token)] ?? widget.tokens[seat]![token];

  /// Contract C-603. True while (seat, token) is the mover of the walk being
  /// played and its drawn square is one the walk only passes over (a step of
  /// the path other than the last). Such a disc is not an occupant of that
  /// square: it keeps the fan there and does not push a token standing on it
  /// into a shared slot. The walk's last step, a mover held on its old square
  /// before a queued walk starts, and a captured token held before its flight
  /// are not crossing, so they count where they stand.
  bool _isCrossing(int seat, int token) {
    final _Move? move = _playingMove;
    if (move == null ||
        move.captureOnly ||
        move.seat != seat ||
        move.token != token) {
      return false;
    }
    final int? drawn = _override[_key(seat, token)];
    if (drawn == null) {
      return false;
    }
    final List<int> path = _pathFor(move);
    return drawn != path.last && path.contains(drawn);
  }

  void _triggerShake(int tokenIndex) {
    _shakeTimer?.cancel();
    setState(() {
      _shakingToken = tokenIndex;
    });
    _shakeTimer = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      setState(() {
        _shakingToken = null;
      });
    });
  }

  /// [mySeat]'s four token indices grouped by the cell they currently sit
  /// on. Two or more indices land in the same group exactly when C-223's
  /// "stacks" rule applies to them: same seat, same progress. `cellFor`
  /// already gives yard and finished tokens one cell per token index, so
  /// only main-track and home-column progresses ever produce a group of
  /// more than one.
  List<_CellGroup> _cellGroups(int mySeat, double cellSize) {
    final List<int> progresses = widget.tokens[mySeat]!;
    final Map<BoardCell, List<int>> byCell = <BoardCell, List<int>>{};
    for (var index = 0; index < 4; index++) {
      final BoardCell cell = cellFor(
        seat: mySeat,
        progress: progresses[index],
        tokenIndex: index,
      );
      byCell.putIfAbsent(cell, () => <int>[]).add(index);
    }
    final int quarters = viewQuarters(widget.mySeat);
    final List<_CellGroup> groups = <_CellGroup>[];
    for (final MapEntry<BoardCell, List<int>> entry in byCell.entries) {
      final BoardCell viewed = toView(entry.key, quarters);
      final List<int> indices = entry.value..sort();
      // A finished token is drawn in its seat's stack, not on its cell, and a
      // cell never holds two finished tokens of one seat.
      final bool finished = progresses[indices.first] == 57;
      groups.add(
        _CellGroup(
          center: finished
              ? _finishedLayout(
                  seat: mySeat,
                  rank: _finishedRank(
                    seat: mySeat,
                    tokenIndex: indices.first,
                    tokens: widget.tokens,
                  ),
                  cellSize: cellSize,
                  quarters: quarters,
                  seatsInPlay: widget.seatsInPlay,
                ).center
              : Offset(
                  viewed.col * cellSize + cellSize / 2,
                  viewed.row * cellSize + cellSize / 2,
                ),
          indices: indices,
        ),
      );
    }
    return groups;
  }

  void _handleTapUp(TapUpDetails details, double cellSize, double tokenSize) {
    if (!widget.interactive) {
      return;
    }
    final int? mySeat = widget.mySeat;
    if (mySeat == null) {
      return;
    }
    final double hitSize = _tokenHitSize(tokenSize);
    final List<_CellGroup> groups = _cellGroups(mySeat, cellSize);

    _CellGroup? best;
    double bestDistance = double.infinity;
    for (final _CellGroup group in groups) {
      final double dx = (details.localPosition.dx - group.center.dx).abs();
      final double dy = (details.localPosition.dy - group.center.dy).abs();
      if (dx > hitSize / 2 || dy > hitSize / 2) {
        continue;
      }
      final double distance = (details.localPosition - group.center).distance;
      if (distance < bestDistance) {
        bestDistance = distance;
        best = group;
      }
    }
    if (best == null) {
      return;
    }

    _resolveTap(best.indices);
  }

  /// The one place a tap -- real or Semantics -- turns into either
  /// `onTokenTap` or `onIllegalTokenTap` plus a shake. [indices] is every
  /// index of mine sharing the tapped cell, sorted ascending: the stack rule
  /// is "the lowest legal index on that cell", so a legal hit here always
  /// resolves the same way regardless of which stacked token the tap or the
  /// Semantics action actually named.
  void _resolveTap(List<int> indices) {
    final List<int> legalHere =
        indices.where((int index) => widget.legal.contains(index)).toList()
          ..sort();
    if (legalHere.isNotEmpty) {
      widget.onTokenTap?.call(legalHere.first);
      return;
    }

    final int shakeIndex = indices.first;
    widget.onIllegalTokenTap?.call(shakeIndex);
    _triggerShake(shakeIndex);
  }

  /// Every index of [mySeat] sharing the same cell as [tokenIndex], sorted
  /// ascending -- the Semantics path's way of asking the same "what shares
  /// this cell" question [_cellGroups] answers for a pixel tap, without
  /// needing a cell size to do it.
  List<int> _groupIndicesFor(int mySeat, int tokenIndex) {
    final List<int> progresses = widget.tokens[mySeat]!;
    final BoardCell cell = cellFor(
      seat: mySeat,
      progress: progresses[tokenIndex],
      tokenIndex: tokenIndex,
    );
    return <int>[
      for (var i = 0; i < 4; i++)
        if (cellFor(seat: mySeat, progress: progresses[i], tokenIndex: i) ==
            cell)
          i,
    ]..sort();
  }

  /// Every widget one seat's identity contributes to the stack: the turn
  /// glow behind its whole yard, the "this one is mine" ring around it, and
  /// its name chip, in that order so the tokens drawn afterward always sit
  /// on top of all three. Contract C-248; an empty list for a seat with
  /// nothing to show (no [LudoBoard.seatNames] entry, not [LudoBoard.turnSeat],
  /// not [LudoBoard.mySeat]).
  List<Widget> _seatIdentityLayer({
    required int seat,
    required double cellSize,
  }) {
    final BoardCell origin = yardQuadrantOrigin(seat);
    final ({int col, int row, int width, int height}) viewed = _viewBlock(
      col: origin.col,
      row: origin.row,
      width: yardQuadrantSide,
      height: yardQuadrantSide,
      quarters: viewQuarters(widget.mySeat),
    );
    final BoardCell viewedOrigin = BoardCell(viewed.col, viewed.row);
    final double left = viewedOrigin.col * cellSize;
    final double top = viewedOrigin.row * cellSize;
    final double side = yardQuadrantSide * cellSize;

    final List<Widget> layer = <Widget>[];

    if (widget.turnSeat == seat) {
      layer.add(
        Positioned(
          left: left,
          top: top,
          width: side,
          height: side,
          child: IgnorePointer(
            child: KeyedSubtree(
              key: Key('board-turn-yard-$seat'),
              child: _TurnGlow(color: LudoColors.seats[seat]),
            ),
          ),
        ),
      );
    }

    // C-248 rule 2, read literally: the ring follows mySeat and seatNames
    // being given at all, not whether seatNames happens to name mySeat
    // itself -- the ring is the colour signal P9 asks to stand beside the
    // name, not a part of the name chip.
    if (widget.mySeat == seat && widget.seatNames != null) {
      layer.add(
        Positioned(
          key: const Key('board-my-yard'),
          left: left,
          top: top,
          width: side,
          height: side,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: LudoColors.seats[seat], width: 3),
              ),
            ),
          ),
        ),
      );
    }

    final String? name = widget.seatNames?[seat];
    if (name != null) {
      layer.add(
        _nameChip(
          seat: seat,
          name: name,
          cellSize: cellSize,
          origin: viewedOrigin,
        ),
      );
    }

    return layer;
  }

  /// How wide [text] sets on one line of a name chip.
  double _chipTextWidth(
    String text,
    double fontSize,
    FontWeight weight,
    TextDirection direction,
    TextStyle ambientStyle,
  ) {
    // The chip's `Text` inherits whatever is ambient (letter spacing and the
    // rest) under its own family, size and weight, so measure the same.
    final TextPainter painter = TextPainter(
      text: TextSpan(
        text: text,
        style: ambientStyle.merge(
          TextStyle(
            fontFamily: kLudoFontFamily,
            fontFamilyFallback: kLudoFontFallbacks,
            fontSize: fontSize,
            fontWeight: weight,
          ),
        ),
      ),
      textDirection: direction,
      textScaler: TextScaler.noScaling,
      maxLines: 1,
    )..layout();
    final double width = painter.width;
    painter.dispose();
    return width;
  }

  /// C-339 decision 2: "You" gives way before the name does -- the name is
  /// what a player is actually reading, "You" is the badge beside it --
  /// so when the two do not both fit at their own base size (board art,
  /// no system scaling, contract decision 1), "You" is the one asked to
  /// shrink first, down to its own floor (7px, unchanged), before the
  /// name gives up anything at all. Only once "You" is already at that
  /// floor and the pair still does not fit does the name shrink too, into
  /// whatever "You" at its floor left over, never below its own floor
  /// (10px, A2). Both are measured with a disposable [TextPainter], laid
  /// out unconstrained, in the same font and weight the chip itself
  /// paints ([kLudoFontFamily] / [kLudoFontFallbacks] -- the name's own
  /// `FontWeight.w600` matters here, semibold glyphs measure wider than
  /// the regular weight "You" uses). A small margin against rounding
  /// keeps a fit that is merely exact from reading as a one-pixel
  /// overflow. A name over 10 characters can still ask for a scale the
  /// floor refuses: `Flexible` and `TextOverflow.ellipsis` on the actual
  /// `Text` below are what the contract's "may still ellipsize" leans on
  /// when that happens.
  ({double name, double? you}) _fittedChipFontSizes({
    required String name,
    required String? you,
    required double baseNameFontSize,
    required double baseYouFontSize,
    required double available,
    required TextDirection direction,
    required TextStyle ambientStyle,
  }) {
    const double nameFloor = 10.0;
    const double youFloor = 7.0;
    const double safetyMargin = 0.98;
    // A flat, visually-silent 1px held back from whatever the geometry
    // offers: the branch that keeps one side at its full base size (no
    // ratio, so no `safetyMargin` of its own) would otherwise sit exactly
    // on the boundary, where this measurement's own rounding and the
    // live `RenderParagraph`'s do not quite have to agree.
    available = math.max(0.0, available - 1.0);

    // The real `Text` below inherits (`TextStyle.inherit` defaults true)
    // whatever is ambient -- letter spacing and the rest of it -- merged
    // under the fontFamily/size/weight it sets itself; measuring against
    // the bare override alone under-counts exactly that inherited part.
    double naturalWidth(String text, double fontSize, FontWeight weight) =>
        _chipTextWidth(text, fontSize, weight, direction, ambientStyle);

    final double nameNaturalBase = naturalWidth(
      name,
      baseNameFontSize,
      FontWeight.w600,
    );

    if (you == null) {
      if (available >= nameNaturalBase || nameNaturalBase <= 0) {
        return (name: baseNameFontSize, you: null);
      }
      final double scale = math.min(
        1.0,
        math.max(
          (available / nameNaturalBase) * safetyMargin,
          nameFloor / baseNameFontSize,
        ),
      );
      return (name: math.max(nameFloor, baseNameFontSize * scale), you: null);
    }

    final double youNaturalBase = naturalWidth(
      you,
      baseYouFontSize,
      FontWeight.normal,
    );

    if (nameNaturalBase + youNaturalBase <= available) {
      return (name: baseNameFontSize, you: baseYouFontSize);
    }

    final double availableForYouAtFullName = math.max(
      0.0,
      available - nameNaturalBase,
    );
    if (availableForYouAtFullName >=
            youNaturalBase * (youFloor / baseYouFontSize) ||
        youNaturalBase <= 0) {
      // The name keeps its own base size; "You" alone shrinks (never below
      // its own floor) to make room for it.
      final double youScale = youNaturalBase <= 0
          ? 1.0
          : math.min(
              1.0,
              math.max(
                (availableForYouAtFullName / youNaturalBase) * safetyMargin,
                youFloor / baseYouFontSize,
              ),
            );
      return (
        name: baseNameFontSize,
        you: math.max(youFloor, baseYouFontSize * youScale),
      );
    }

    // "You" at its own floor still leaves the name short of room: pin
    // "You" there and let the name shrink into what is left, never below
    // its own floor.
    final double youNaturalAtFloor = naturalWidth(
      you,
      youFloor,
      FontWeight.normal,
    );
    final double availableForName = math.max(
      0.0,
      available - youNaturalAtFloor,
    );
    final double nameScale = nameNaturalBase <= 0
        ? 1.0
        : math.min(
            1.0,
            math.max(
              (availableForName / nameNaturalBase) * safetyMargin,
              nameFloor / baseNameFontSize,
            ),
          );
    return (
      name: math.max(nameFloor, baseNameFontSize * nameScale),
      you: youFloor,
    );
  }

  /// [seat]'s name chip: a pill in [LudoColors.seats][seat], sat in the row
  /// of its yard that touches the real edge of the board (the top row for
  /// the two top yards, the bottom row for the two bottom ones), centred
  /// across the yard's own width. Contract C-264 rule A1 drops the old
  /// "never touch a yard token's 48dp hit box" test -- that hit box is
  /// bigger than the row itself at phone widths, which is exactly what left
  /// the chip a sliver -- for the narrower one the rule actually asks for:
  /// never paint over a yard token's own drawn disc. Rule A2 then sizes the
  /// chip from the row, not from whatever the tokens leave over: the row's
  /// full height less a small cosmetic inset, pulled back further only if a
  /// disc genuinely reaches into the row.
  Widget _nameChip({
    required int seat,
    required String name,
    required double cellSize,
    required BoardCell origin,
  }) {
    final bool edgeIsTop = origin.row == 0;
    final double rowTop = edgeIsTop
        ? origin.row * cellSize
        : (origin.row + yardQuadrantSide - 1) * cellSize;
    final double rowBottom = rowTop + cellSize;

    // A2's "small inset", comfortably inside its "at most 15% of the cell"
    // ceiling, kept on the row's inner side so the chip still sits flush
    // against the board's real outer edge.
    final double cosmeticInset = cellSize * 0.10;
    double innerBound = edgeIsTop
        ? rowBottom - cosmeticInset
        : rowTop + cosmeticInset;

    // A1: pull back further only if a yard token's actual painted disc (not
    // its enlarged hit box) reaches into the row. At this board's own
    // proportions a yard slot's disc never does -- it sits on the centre of
    // its cell, inside the row next to the edge one -- but the rule reads "never
    // overlaps the disc", not "never overlaps it given today's numbers", so
    // the clamp stays rather than being assumed away.
    for (var tokenIndex = 0; tokenIndex < 4; tokenIndex++) {
      final Rect discRect = _tokenDrawnRect(
        seat: seat,
        tokenIndex: tokenIndex,
        progress: -1,
        cellSize: cellSize,
        mySeat: widget.mySeat,
        tokens: widget.tokens,
        seatsInPlay: widget.seatsInPlay,
      );
      if (discRect.bottom <= rowTop || discRect.top >= rowBottom) {
        continue;
      }
      if (edgeIsTop) {
        innerBound = math.min(innerBound, discRect.top);
      } else {
        innerBound = math.max(innerBound, discRect.bottom);
      }
    }

    final double chipTop = edgeIsTop ? rowTop : innerBound;
    final double chipBottom = edgeIsTop ? innerBound : rowBottom;
    final double chipHeight = math.max(0.0, chipBottom - chipTop);
    final double chipWidth = yardQuadrantSide * cellSize;
    final double chipLeft = origin.col * cellSize;

    final Color seatColor = LudoColors.seats[seat];
    final Color ink = contrastingInk(seatColor);
    final bool isMine = widget.mySeat == seat;
    final String? you = isMine ? widget.youLabel : null;
    // A2: about 60% of the chip height, never below 10 logical px -- the
    // old 7px floor is exactly what let the name itself go unreadable even
    // once the chip stopped being a sliver. These are the chip's own
    // *base* sizes -- what it draws when there is room -- not yet the
    // sizes it actually paints; C-339 decision 2 may shrink both of them
    // together, see `_fittedChipFontSizes` below.
    final double baseNameFontSize = math.max(10.0, chipHeight * 0.6);
    final double baseYouFontSize = math.max(7.0, chipHeight * 0.55);
    // Rule 3: the chip draws no disc of its own today (it is a plain pill
    // around the name); this is the one this rule adds, as tall as the
    // chip's inner content height -- chipHeight less the vertical padding
    // already applied below -- holding the seat's mark at half that disc's
    // own diameter.
    final double chipVerticalPadding = chipHeight * 0.08;
    final double nameDiscSize = math.max(
      0.0,
      chipHeight - chipVerticalPadding * 2,
    );
    // C-339 decision 1: the chip's text is board art, not system text --
    // it is measured and painted with no system scaling at all, the same
    // at every text-size setting. Width left for the name and "You" once
    // the fixed parts of the row (the two outer/inner paddings, the mark
    // disc, the spacer before the name, and -- when there is a "You" --
    // the spacer before it) are taken out.
    final double contentMaxWidth = math.max(0.0, chipWidth - cellSize * 1.0);
    // C-597 D2: an away mark takes a disc-sized icon and the same gap, out of
    // the width the font fit is given.
    final String? awayLine = widget.awaySeats[seat];
    final int? place = widget.seatPlaces[seat];
    final bool retired = widget.retiredSeats.contains(seat);
    final String? flagCode =
        countryFlagEmoji(widget.seatCountries[seat]) == null
        ? null
        : widget.seatCountries[seat];
    final bool computer = widget.computerSeats.contains(seat);
    final bool nameTappable =
        widget.onNameTap != null && widget.nameTapSeats.contains(seat);
    // The host's name target follows the chip at the slot's own size.
    _nameTapSizes[seat] = Size(
      math.max(_kAwayTapTarget, chipWidth - cellSize * 0.4),
      math.max(_kAwayTapTarget, chipHeight),
    );
    final bool awayTappable =
        awayLine != null &&
        widget.onAwayTap != null &&
        widget.awayTapSeats.contains(seat);
    final double textAvailableWidth = math.max(
      0.0,
      contentMaxWidth -
          nameDiscSize -
          cellSize * 0.15 -
          (you != null ? cellSize * 0.15 : 0.0) -
          (awayLine != null ? nameDiscSize + cellSize * 0.15 : 0.0) -
          (computer ? nameDiscSize + cellSize * 0.15 : 0.0) -
          // X227: the flag is set at the name's fitted size, which is never
          // above the base size, so the base size is the room it can take.
          (flagCode != null
              ? baseNameFontSize * kCountryFlagWidthFactor + cellSize * 0.15
              : 0.0) -
          (place != null || retired ? nameDiscSize + cellSize * 0.15 : 0.0),
    );
    final ({double name, double? you}) fittedFontSizes = _fittedChipFontSizes(
      name: name,
      you: you,
      baseNameFontSize: baseNameFontSize,
      baseYouFontSize: baseYouFontSize,
      available: textAvailableWidth,
      direction: Directionality.of(context),
      ambientStyle: DefaultTextStyle.of(context).style,
    );
    final double nameFontSize = fittedFontSizes.name;
    final double? youFontSize = fittedFontSizes.you;

    // X332: on a very small board the marks and "You" (which stops at its
    // font floor) are wider than the chip even with the name gone.
    final double gap = cellSize * 0.15;
    final double discAndGap = nameDiscSize + gap;
    final double besideName =
        discAndGap +
        (computer ? discAndGap : 0.0) +
        (flagCode != null
            ? nameFontSize * kCountryFlagWidthFactor + gap
            : 0.0) +
        (place != null || retired ? discAndGap : 0.0) +
        (awayLine != null ? discAndGap : 0.0) +
        (you != null
            ? gap +
                  _chipTextWidth(
                    you,
                    youFontSize!,
                    FontWeight.normal,
                    Directionality.of(context),
                    DefaultTextStyle.of(context).style,
                  )
            : 0.0);
    final bool crowded = besideName > contentMaxWidth;
    final Widget nameText = Text(
      name,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      // C-339 decision 1: pinned to the board's own measure, never the
      // system text scale.
      textScaler: TextScaler.noScaling,
      style: TextStyle(
        color: ink,
        fontFamily: kLudoFontFamily,
        fontFamilyFallback: kLudoFontFallbacks,
        fontSize: nameFontSize,
        fontWeight: FontWeight.w600,
      ),
    );

    final BoardChatPop? pop = widget.chatPop;
    return Positioned(
      // Keyed so a turn glow coming and going in the list does not hand this
      // slot to another child and restart the pop. C-500 D6.
      key: ValueKey<String>('board-name-chip-slot-$seat'),
      left: chipLeft,
      top: chipTop,
      width: chipWidth,
      height: chipHeight,
      child: IgnorePointer(
        child: Center(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: cellSize * 0.2),
            child: _ChipPop(
              seat: seat,
              fromTop: edgeIsTop,
              serial: (pop != null && pop.seat == seat) ? pop.serial : null,
              child: _awayChip(
                awayLine,
                child: _nameTapAnchor(
                  seat,
                  nameTappable,
                  child: DecoratedBox(
                    key: Key('board-seat-name-$seat'),
                    decoration: BoxDecoration(
                      color: seatColor,
                      borderRadius: BorderRadius.circular(chipHeight),
                      // C-639 D7: the chip now sits on a band of its own
                      // colour, the rim keeps it a separate object.
                      border: Border.all(color: LudoColors.dieFace, width: 1.5),
                    ),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: cellSize * 0.3,
                        vertical: chipHeight * 0.08,
                      ),
                      child: _chipContent(
                        crowded: crowded,
                        width: contentMaxWidth,
                        height: nameDiscSize,
                        row: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Container(
                              key: Key('board-seat-name-$seat-mark'),
                              width: nameDiscSize,
                              height: nameDiscSize,
                              decoration: BoxDecoration(
                                color: seatColor,
                                shape: BoxShape.circle,
                              ),
                              child: Center(
                                child: SeatMark(
                                  seat: seat,
                                  size: nameDiscSize * 0.5,
                                ),
                              ),
                            ),
                            SizedBox(width: cellSize * 0.15),
                            if (computer) ...<Widget>[
                              _computerMark(seat, nameDiscSize, ink),
                              SizedBox(width: cellSize * 0.15),
                            ],
                            if (flagCode != null) ...<Widget>[
                              CountryFlag(
                                key: Key('board-seat-flag-$seat'),
                                code: flagCode,
                                fontSize: nameFontSize,
                                scaled: false,
                              ),
                              SizedBox(width: cellSize * 0.15),
                            ],
                            if (crowded)
                              SizedBox(width: 0, child: nameText)
                            else
                              Flexible(child: nameText),
                            if (you != null) ...<Widget>[
                              SizedBox(width: cellSize * 0.15),
                              // Not `Flexible`: `_fittedChipFontSizes` already sized
                              // this and the name above it to share the chip's
                              // width honestly (by how wide each actually is at its
                              // own font size), not by `Flex`'s own equal-by-default
                              // split of whatever is left -- a plain child takes
                              // exactly the natural width that sizing computed, and
                              // the name's own `Flexible` absorbs whatever is left
                              // over (or, past the 10-character guarantee, still
                              // ellipsizes).
                              Text(
                                you,
                                key: const Key('board-seat-you'),
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.ellipsis,
                                textScaler: TextScaler.noScaling,
                                style: TextStyle(
                                  color: ink,
                                  fontFamily: kLudoFontFamily,
                                  fontFamilyFallback: kLudoFontFallbacks,
                                  fontSize: youFontSize,
                                ),
                              ),
                            ],
                            if (place != null) ...<Widget>[
                              SizedBox(width: cellSize * 0.15),
                              _placeBadge(seat, place, nameDiscSize),
                            ] else if (retired) ...<Widget>[
                              SizedBox(width: cellSize * 0.15),
                              _outMark(seat, nameDiscSize, ink),
                            ],
                            if (awayLine != null) ...<Widget>[
                              SizedBox(width: cellSize * 0.15),
                              if (awayTappable)
                                CompositedTransformTarget(
                                  link: _awayLinkFor(seat),
                                  child: SizedBox(
                                    width: nameDiscSize,
                                    height: nameDiscSize,
                                    child: Icon(
                                      Icons.wifi_off_rounded,
                                      size: nameDiscSize,
                                      color: ink,
                                    ),
                                  ),
                                )
                              else
                                SizedBox(
                                  key: Key('board-seat-away-$seat'),
                                  width: nameDiscSize,
                                  height: nameDiscSize,
                                  child: Icon(
                                    Icons.wifi_off_rounded,
                                    size: nameDiscSize,
                                    color: ink,
                                  ),
                                ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The chip's row. A crowded one is drawn small enough to fit, so the chip
  /// keeps its size and every mark stays on it.
  Widget _chipContent({
    required bool crowded,
    required double width,
    required double height,
    required Widget row,
  }) {
    if (!crowded) {
      return row;
    }
    return SizedBox(
      width: width,
      height: height,
      child: FittedBox(fit: BoxFit.scaleDown, child: row),
    );
  }

  final Map<int, LayerLink> _nameLinks = <int, LayerLink>{};

  /// The size each seat's name target takes, set where its chip is laid out.
  final Map<int, Size> _nameTapSizes = <int, Size>{};

  LayerLink _nameLinkFor(int seat) =>
      _nameLinks.putIfAbsent(seat, LayerLink.new);

  /// C-708: a chip the host may tap is linked to its target; any other chip
  /// is drawn as it always was.
  Widget _nameTapAnchor(int seat, bool tappable, {required Widget child}) {
    if (!tappable) {
      return child;
    }
    return CompositedTransformTarget(link: _nameLinkFor(seat), child: child);
  }

  /// C-708: the host's tap target for a seat's name chip, centred on the
  /// chip through a [LayerLink] so it stays on it wherever the chip sits or
  /// pops, and never smaller than [_kAwayTapTarget] either way.
  Widget _nameTapTarget(int seat) {
    final Size size =
        _nameTapSizes[seat] ?? const Size(_kAwayTapTarget, _kAwayTapTarget);
    return CompositedTransformFollower(
      key: ValueKey<String>('board-seat-name-follower-$seat'),
      link: _nameLinkFor(seat),
      showWhenUnlinked: false,
      targetAnchor: Alignment.center,
      followerAnchor: Alignment.center,
      child: Semantics(
        button: true,
        label: widget.seatNames?[seat],
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => widget.onNameTap?.call(seat),
          child: SizedBox(width: size.width, height: size.height),
        ),
      ),
    );
  }

  /// C-708: the robot mark on a computer seat's name chip, a disc-sized glyph
  /// in the chip's ink, spoken as the words the lobby uses for it.
  Widget _computerMark(int seat, double size, Color ink) {
    return Semantics(
      key: Key('board-seat-bot-$seat'),
      label: AppLocalizations.of(context).seatOriginBot,
      child: ExcludeSemantics(
        child: SizedBox(
          width: size,
          height: size,
          child: Icon(Icons.smart_toy_rounded, size: size, color: ink),
        ),
      ),
    );
  }

  final Map<int, LayerLink> _awayLinks = <int, LayerLink>{};

  LayerLink _awayLinkFor(int seat) =>
      _awayLinks.putIfAbsent(seat, LayerLink.new);

  /// The host's tap target for an away mark: a [_kAwayTapTarget] square
  /// centred on the mark the chip draws, which is far smaller. It follows the
  /// mark through a [LayerLink], so it stays on it wherever the chip sits.
  Widget _awayTapTarget(int seat) {
    return CompositedTransformFollower(
      key: ValueKey<String>('board-seat-away-follower-$seat'),
      link: _awayLinkFor(seat),
      showWhenUnlinked: false,
      targetAnchor: Alignment.center,
      followerAnchor: Alignment.center,
      child: Semantics(
        button: true,
        label: widget.awaySeats[seat],
        child: GestureDetector(
          key: Key('board-seat-away-$seat'),
          behavior: HitTestBehavior.opaque,
          onTap: () => widget.onAwayTap?.call(seat),
          child: const SizedBox(
            width: _kAwayTapTarget,
            height: _kAwayTapTarget,
          ),
        ),
      ),
    );
  }

  /// A finished seat's place on its name chip: the number in a gold disc, so
  /// the place never rests on colour alone. Spoken as the ordinal word.
  Widget _placeBadge(int seat, int place, double size) {
    final String ordinal = placeWord(AppLocalizations.of(context), place);
    return Semantics(
      key: Key('board-seat-place-$seat'),
      container: true,
      excludeSemantics: true,
      label: ordinal,
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: const BoxDecoration(
          color: LudoColors.gold,
          shape: BoxShape.circle,
        ),
        child: Text(
          place.toString(),
          maxLines: 1,
          softWrap: false,
          textScaler: TextScaler.noScaling,
          style: TextStyle(
            color: LudoColors.ink,
            fontFamily: kLudoFontFamily,
            fontFamilyFallback: kLudoFontFallbacks,
            fontSize: size * 0.62,
            fontWeight: FontWeight.w800,
            height: 1,
          ),
        ),
      ),
    );
  }

  /// A retired seat's mark beside its name: an X, readable without colour.
  Widget _outMark(int seat, double size, Color ink) {
    return Semantics(
      key: Key('board-seat-out-$seat'),
      container: true,
      excludeSemantics: true,
      label: AppLocalizations.of(context).endPlaceOut,
      child: SizedBox(
        width: size,
        height: size,
        child: Icon(Icons.close_rounded, size: size, color: ink),
      ),
    );
  }

  /// C-597 D2: an away seat's chip is drawn at 0.6 opacity and says [line]
  /// to TalkBack in place of the bare name. No line, the chip as it was.
  Widget _awayChip(String? line, {required Widget child}) {
    if (line == null) {
      return child;
    }
    return Semantics(
      container: true,
      label: line,
      excludeSemantics: true,
      child: Opacity(opacity: 0.6, child: child),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      key: const Key('ludo-board'),
      builder: (context, constraints) {
        final side = _squareSide(constraints);
        final double cellSize = side / 15;
        final double tokenSize = cellSize * 0.7;
        return Center(
          child: SizedBox(
            width: side,
            height: side,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (details) => _handleTapUp(details, cellSize, tokenSize),
              child: Stack(
                alignment: Alignment.topLeft,
                // C-471 D4: the hint arrow may stand above a token on the
                // top row, outside the board square. Without a hint the
                // clip is what it always was.
                clipBehavior: widget.hint != null ? Clip.none : Clip.hardEdge,
                children: [
                  Positioned.fill(
                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: _BoardPainter(
                          seatsInPlay: widget.seatsInPlay,
                          mySeat: widget.mySeat,
                        ),
                      ),
                    ),
                  ),
                  ..._safeSquareMarks(cellSize, widget.mySeat),
                  for (final seat in widget.seatsInPlay)
                    ..._seatIdentityLayer(seat: seat, cellSize: cellSize),
                  // C-708: below the away marks' own targets, so an away
                  // mark keeps its tap.
                  if (widget.onNameTap != null)
                    for (final int seat in widget.seatsInPlay)
                      if (widget.nameTapSeats.contains(seat) &&
                          widget.seatNames?[seat] != null)
                        _nameTapTarget(seat),
                  if (widget.onAwayTap != null)
                    for (final int seat in widget.seatsInPlay)
                      if (widget.awayTapSeats.contains(seat) &&
                          widget.awaySeats.containsKey(seat) &&
                          widget.seatNames?[seat] != null)
                        _awayTapTarget(seat),
                  // C-465 D2, D4: above the yard glow, below the tokens,
                  // the thrown die, the safe cue and the face picker.
                  // One slot for the whole layer, so a die or a record
                  // appearing does not move the thrown-die overlay and
                  // restart its flight (C-465 D3).
                  Positioned.fill(
                    child: _SeatPieceLayer(pieces: _seatPieces(cellSize)),
                  ),
                  for (final int seat in _tokenPaintSeats())
                    for (var tokenIndex = 0; tokenIndex < 4; tokenIndex++)
                      ..._tokenLayer(
                        seat: seat,
                        tokenIndex: tokenIndex,
                        cellSize: cellSize,
                      ),
                  // X190: each seat's finished count, above the stacked discs.
                  // One slot that is always there, so a badge coming or going
                  // never shifts the layers after it.
                  _finishedCounts(cellSize),
                  // C-577: the landing marks, above every disc, in one slot
                  // that is always there so the layers after it never shift.
                  _landingMarks(cellSize),
                  // C-471 D4: above my disc, under the thrown die and the
                  // face picker. IgnorePointer, so a tap lands on the token.
                  if (widget.hint != null && widget.mySeat != null)
                    _hintMarker(cellSize),
                  // C-468 D5: above tokens, seat dice and the record;
                  // below the thrown die and the face picker. IgnorePointer
                  // so the face never takes a tap.
                  if (widget.gloat != null) _gloatLayer(cellSize),
                  if (widget.overlay != null)
                    Positioned.fill(child: widget.overlay!),
                  if (widget.safeCue != null)
                    Positioned.fill(
                      child: _AnchoredSafeCue(
                        cue: widget.safeCue!,
                        cellSize: cellSize,
                        mySeat: widget.mySeat,
                      ),
                    ),
                  // X250: the seat controls, above the tokens and the
                  // overlay so a tap reaches them, below the face picker.
                  // One slot that is always there, so the layers after it
                  // never shift.
                  _seatControls(cellSize),
                  // C-462 D5: above every other layer, the thrown die and
                  // the safe cue included. Absent when [facePick] is null.
                  if (widget.facePick != null && widget.mySeat != null)
                    _anchoredFacePick(cellSize),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// X250: [LudoBoard.seatEdgeControls] and [LudoBoard.seatInnerControls]
  /// in the free two by two cells beside the yard's die spot (rows 2 and 3
  /// of the yard, columns 0 and 1 or 4 and 5), centred there on a box of at
  /// least [_kSeatControlMin].
  Widget _seatControls(double cellSize) {
    final List<Widget> children = <Widget>[];
    final double box = math.max(2 * cellSize, _kSeatControlMin);
    void place(int seat, Widget child, {required bool edge}) {
      if (!widget.seatsInPlay.contains(seat)) {
        return;
      }
      final ({double left, double top, double side, BoardCell origin}) yard =
          _viewedYard(cellSize, seat);
      final bool yardAtLeft = yard.left < cellSize / 2;
      final bool left = edge ? yardAtLeft : !yardAtLeft;
      final double cx = yard.left + (left ? 1 : 5) * cellSize;
      final double cy = yard.top + 3 * cellSize;
      children.add(
        Positioned(
          key: ValueKey<String>(
            'seat-control-${edge ? 'edge' : 'inner'}-$seat',
          ),
          left: cx - box / 2,
          top: cy - box / 2,
          width: box,
          height: box,
          child: Center(child: child),
        ),
      );
    }

    widget.seatEdgeControls.forEach(
      (int seat, Widget child) => place(seat, child, edge: true),
    );
    widget.seatInnerControls.forEach(
      (int seat, Widget child) => place(seat, child, edge: false),
    );
    return Positioned.fill(child: Stack(children: children));
  }

  /// The viewed 6 by 6 yard of [seat]: its top-left and its side, in pixels.
  ({double left, double top, double side, BoardCell origin}) _viewedYard(
    double cellSize,
    int seat,
  ) {
    final BoardCell origin = yardQuadrantOrigin(seat);
    final ({int col, int row, int width, int height}) viewed = _viewBlock(
      col: origin.col,
      row: origin.row,
      width: yardQuadrantSide,
      height: yardQuadrantSide,
      quarters: viewQuarters(widget.mySeat),
    );
    return (
      left: viewed.col * cellSize,
      top: viewed.row * cellSize,
      side: yardQuadrantSide * cellSize,
      origin: BoardCell(viewed.col, viewed.row),
    );
  }

  /// C-468 D5. Diameter is two cells, centred on the viewed yard, the
  /// same point a seat die uses. Not shrunk out of the yard tokens' way:
  /// the face sits above them.
  Widget _gloatLayer(double cellSize) {
    final BoardGloat gloat = widget.gloat!;
    final int seat = gloat.seat;
    if (seat < 0 || seat > 3) {
      return const SizedBox.shrink();
    }
    final ({double left, double top, double side, BoardCell origin}) yard =
        _viewedYard(cellSize, seat);
    final Offset center = Offset(
      yard.left + yard.side / 2,
      yard.top + yard.side / 2,
    );
    final double diameter = cellSize * 2;
    return Positioned(
      left: center.dx - diameter / 2,
      top: center.dy - diameter / 2,
      width: diameter,
      height: diameter,
      child: IgnorePointer(
        child: CaptureGloat(
          seat: seat,
          serial: gloat.serial,
          yielding: gloat.yielding,
          diameter: diameter,
          cellSize: cellSize,
          // C-662 T2: the board square in the face's own coordinates, so
          // the line shifts inward near an edge.
          bounds: Rect.fromLTWH(
            -(center.dx - diameter / 2),
            -(center.dy - diameter / 2),
            cellSize * 15,
            cellSize * 15,
          ),
        ),
      ),
    );
  }

  /// C-465 D2 and D4, in paint order: dice, then the record.
  List<_SeatPiece> _seatPieces(double cellSize) {
    return <_SeatPiece>[
      ..._seatDiePieces(cellSize),
      ..._seatRecordPieces(cellSize),
    ];
  }

  /// C-465 D2. Centred on the yard. Side starts at two cells and shrinks,
  /// never moves, when a yard-slot disc of that seat reaches in. The same
  /// measurement [_nameChip] uses: [_tokenDrawnRect] at progress -1.
  List<_SeatPiece> _seatDiePieces(double cellSize) {
    if (widget.seatDice.isEmpty) {
      return const <_SeatPiece>[];
    }
    final List<_SeatPiece> layer = <_SeatPiece>[];
    for (final SeatDie die in widget.seatDice) {
      if (die.seat < 0 || die.seat > 3) {
        continue;
      }
      final ({double left, double top, double side, BoardCell origin}) yard =
          _viewedYard(cellSize, die.seat);
      final Offset center = Offset(
        yard.left + yard.side / 2,
        yard.top + yard.side / 2,
      );
      final double side = _seatDieSide(die.seat, cellSize, center);
      if (side <= 0) {
        continue;
      }
      final String name = widget.seatNames?[die.seat] ?? '';
      layer.add(
        _SeatPiece(
          id: 'die-${die.seat}',
          rect: Rect.fromCenter(center: center, width: side, height: side),
          child: IgnorePointer(
            child: SeatDieView(die: die, name: name, side: side),
          ),
        ),
      );
    }
    return layer;
  }

  /// Largest half-side of a square centred on [center] that does not
  /// overlap [disc]. Zero when the disc covers the centre.
  double _halfClearOf(Offset center, Rect disc) {
    final List<double> gaps = <double>[
      center.dx - disc.right,
      disc.left - center.dx,
      center.dy - disc.bottom,
      disc.top - center.dy,
    ];
    double best = 0;
    for (final double gap in gaps) {
      if (gap > best) {
        best = gap;
      }
    }
    return best;
  }

  double _seatDieSide(int seat, double cellSize, Offset center) {
    double half = cellSize;
    for (var tokenIndex = 0; tokenIndex < 4; tokenIndex++) {
      final Rect disc = _tokenDrawnRect(
        seat: seat,
        tokenIndex: tokenIndex,
        progress: -1,
        cellSize: cellSize,
        mySeat: widget.mySeat,
        tokens: widget.tokens,
        seatsInPlay: widget.seatsInPlay,
      );
      final double allowed = _halfClearOf(center, disc);
      if (allowed < half) {
        half = allowed;
      }
    }
    return half * 2;
  }

  /// C-465 D4. The yard row that touches the track, opposite the name
  /// chip's edge row. Height is that row less the name chip's cosmetic
  /// inset, pulled back further if a yard-slot disc reaches in. Width is
  /// the yard's. Centred across that width by [SeatYardRecord].
  List<_SeatPiece> _seatRecordPieces(double cellSize) {
    final SeatRollRecord? record = widget.seatRecord;
    if (record == null || record.seat < 0 || record.seat > 3) {
      return const <_SeatPiece>[];
    }
    final ({double left, double top, double side, BoardCell origin}) yard =
        _viewedYard(cellSize, record.seat);
    final bool yardOnTop = yard.origin.row == 0;
    final double rowTop = yardOnTop
        ? yard.top + (yardQuadrantSide - 1) * cellSize
        : yard.top;
    final double rowBottom = rowTop + cellSize;
    // The name chip's own inset, on the yard-interior side of this row.
    final double cosmeticInset = cellSize * 0.10;
    double innerBound = yardOnTop
        ? rowTop + cosmeticInset
        : rowBottom - cosmeticInset;
    for (var tokenIndex = 0; tokenIndex < 4; tokenIndex++) {
      final Rect disc = _tokenDrawnRect(
        seat: record.seat,
        tokenIndex: tokenIndex,
        progress: -1,
        cellSize: cellSize,
        mySeat: widget.mySeat,
        tokens: widget.tokens,
        seatsInPlay: widget.seatsInPlay,
      );
      if (disc.bottom <= rowTop || disc.top >= rowBottom) {
        continue;
      }
      if (yardOnTop) {
        innerBound = math.max(innerBound, disc.bottom);
      } else {
        innerBound = math.min(innerBound, disc.top);
      }
    }
    final double recordTop = yardOnTop ? innerBound : rowTop;
    final double recordBottom = yardOnTop ? rowBottom : innerBound;
    final double recordHeight = math.max(0.0, recordBottom - recordTop);
    if (recordHeight <= 0 || yard.side <= 0) {
      return const <_SeatPiece>[];
    }
    return <_SeatPiece>[
      _SeatPiece(
        id: 'record-${record.seat}',
        rect: Rect.fromLTWH(yard.left, recordTop, yard.side, recordHeight),
        child: KeyedSubtree(
          key: Key('board-seat-record-${record.seat}'),
          child: SeatYardRecord(record: record),
        ),
      ),
    ];
  }

  /// [LudoBoard.seatsInPlay], with [LudoBoard.mySeat] moved to the end so
  /// that seat's tokens paint after every other seat. The identity layer
  /// does not use this. A spectator view, or a viewer who is not in the
  /// list, keeps [seatsInPlay] order.
  List<int> _tokenPaintSeats() {
    final int? mine = widget.mySeat;
    final List<int> seats = widget.seatsInPlay;
    if (mine == null || !seats.contains(mine)) {
      return seats;
    }
    return <int>[
      for (final int seat in seats)
        if (seat != mine) seat,
      mine,
    ];
  }

  /// Every widget one (seat, tokenIndex) pair contributes to the stack, in
  /// paint order: the hit-target marker (mine only), the ring or glow
  /// behind the token (mine only, when it applies), then the token itself,
  /// shake-wrapped when it is the one currently shaking.
  List<Widget> _tokenLayer({
    required int seat,
    required int tokenIndex,
    required double cellSize,
  }) {
    final int progress = widget.tokens[seat]![tokenIndex];
    final BoardCell cell = cellFor(
      seat: seat,
      progress: progress,
      tokenIndex: tokenIndex,
    );

    // Hit target and ring follow truth. The disc follows [_drawnProgress],
    // which differs only mid-travel or mid-capture-hold. Both positions
    // come from [_tokenLayout].
    _TokenLayout layoutAt(int atProgress) {
      return _tokenLayout(
        seat: seat,
        tokenIndex: tokenIndex,
        progress: atProgress,
        cellSize: cellSize,
        mySeat: widget.mySeat,
        tokens: widget.tokens,
        seatsInPlay: widget.seatsInPlay,
      );
    }

    // Contract C-408 decision 3: the drawn disc's own shared-vs-fan slot
    // reads every token's occupancy off its drawn position, not truth, so
    // a token already standing on the mover's destination keeps its own
    // layout until the mover's disc actually arrives there too.
    _TokenLayout layoutAtDrawn(int atProgress) {
      return _tokenLayout(
        seat: seat,
        tokenIndex: tokenIndex,
        progress: atProgress,
        cellSize: cellSize,
        mySeat: widget.mySeat,
        tokens: widget.tokens,
        seatsInPlay: widget.seatsInPlay,
        progressOf: _drawnProgress,
        isCrossing: _isCrossing,
      );
    }

    final _TokenLayout atTruth = layoutAt(progress);

    final bool isMine = seat == widget.mySeat;
    final bool legalHere = isMine && widget.legal.contains(tokenIndex);
    final bool autoMoveHere = isMine && widget.autoMoveToken == tokenIndex;
    final bool shakingHere = isMine && _shakingToken == tokenIndex;
    // C-422 D4: while a move is in flight for one of mine, every ring and
    // auto-move mark of mine is hidden, not only the lifted token's own.
    final bool liftActive =
        isMine && widget.interactive && widget.sentToken != null;
    final bool liftedHere = liftActive && widget.sentToken == tokenIndex;
    final int seatRank = _seatRank(seat, widget.mySeat);
    final OrdinalSortKey tokenSortKey = OrdinalSortKey(
      seatRank * 4.0 + tokenIndex,
    );

    // Contract C-408 decisions 1/2: a legal token carries no ring (and no
    // auto-move glow, nested inside it below) while its disc is drawn
    // anywhere other than its truth -- mid-travel, including the travel
    // out of the yard, or mid-capture-hold. The ring starts its pulse the
    // frame the disc actually reaches truth, driven by the very same
    // travel playback that moves the disc (decision 5: no new timer).
    final int drawnProgress = _drawnProgress(seat, tokenIndex);
    final bool atRestAtTruth = drawnProgress == progress;

    final List<Widget> layer = <Widget>[];

    if (isMine && widget.interactive) {
      final Rect hitRect = _tokenHitRect(
        seat: seat,
        tokenIndex: tokenIndex,
        progress: progress,
        cellSize: cellSize,
        mySeat: widget.mySeat,
        tokens: widget.tokens,
        seatsInPlay: widget.seatsInPlay,
      );
      final AppLocalizations loc = AppLocalizations.of(context);
      // C-471 A1: TalkBack reads this hit node, so the hint suffix is
      // appended to the label it already had. The drawn token node
      // below keeps no label.
      final String tokenLabel = loc.gameTokenButton(tokenIndex + 1);
      final MoveHint? hint = widget.hint;
      final String label;
      if (hint != null && hint.token == tokenIndex) {
        final String suffix = widget.hintNamesFace
            ? loc.hintTokenFaceSuffix(hint.face)
            : loc.hintTokenSuffix;
        label = '$tokenLabel, $suffix';
      } else {
        label = tokenLabel;
      }
      layer.add(
        Positioned(
          left: hitRect.left,
          top: hitRect.top,
          width: hitRect.width,
          height: hitRect.height,
          // The Semantics node itself carries the key: a key on a plain
          // child below it (as this used to be) finds a node with no
          // button flag, because getSemantics walks up from the keyed
          // element to whichever ancestor owns the node, and that search
          // does not reliably land back on this one. An opaque MetaData,
          // not a bare SizedBox, inside it: it needs to register its own
          // hit test without painting a colour, so a real tap still
          // lands through the board's outer
          // opaque GestureDetector underneath it exactly as before --
          // this node adds the accessible route, it does not replace the
          // pixel one.
          child: Semantics(
            key: Key('board-token-hit-$seat-$tokenIndex'),
            sortKey: tokenSortKey,
            button: true,
            label: label,
            enabled: legalHere,
            onTap: () => _resolveTap(_groupIndicesFor(seat, tokenIndex)),
            child: const MetaData(
              behavior: HitTestBehavior.opaque,
              child: SizedBox.expand(),
            ),
          ),
        ),
      );
    }

    if (legalHere && atRestAtTruth && !liftActive) {
      final double ringSize = atTruth.size * 1.7;
      // C-223 clarification 2: the legal ring key is present for every
      // legal token, the unique-legal token included; the faster glow key
      // nests around that same ring rather than drawing a second one on
      // top of it. The ring is centred on the token's own centre and
      // scales with the disc it marks.
      //
      // C-417 D1: the glow's own rate difference is gone -- every legal
      // ring, the unique-legal one included, breathes at the same 900ms
      // now, since the countdown arc nested inside the glow key below is
      // the hold's own signal.
      Widget ring = _PulsingRing(period: const Duration(milliseconds: 900));
      double markerSize = ringSize;
      if (autoMoveHere) {
        // D1: the arc's own radius clears the ring's outer edge by at
        // least 1.5x the ring's own peak stroke width (_PulsingRingState's
        // own ceiling, 4.0 reached at full pulse), on each side, so its
        // stroke and the ring's never touch.
        const double ringMaxStrokeWidth = 4.0;
        final double arcSize = ringSize + ringMaxStrokeWidth * 1.5 * 2;
        markerSize = arcSize;
        ring = KeyedSubtree(
          key: Key('board-automove-glow-$seat-$tokenIndex'),
          child: Stack(
            alignment: Alignment.center,
            children: [
              SizedBox(
                key: Key('board-automove-arc-$seat-$tokenIndex'),
                width: arcSize,
                height: arcSize,
                child: const _AutoMoveArc(),
              ),
              SizedBox(width: ringSize, height: ringSize, child: ring),
            ],
          ),
        );
      }
      layer.add(
        Positioned(
          key: Key('board-legal-ring-$seat-$tokenIndex'),
          left: atTruth.center.dx - markerSize / 2,
          top: atTruth.center.dy - markerSize / 2,
          width: markerSize,
          height: markerSize,
          child: ring,
        ),
      );
    }

    // Contract C-252 rule 1: `cell` (board space) still feeds the
    // Semantics identifier. The hit target and the ring read [atTruth].
    // Only the drawn circle below reads `_drawnProgress` (already read
    // above as `drawnProgress`), which is truth too except mid-travel or
    // mid-capture-hold, through [layoutAtDrawn] so its own occupancy
    // follows decision 3. A step along the path is not an occupant of the
    // cell it is crossing, so it keeps the fan; the square it has actually
    // landed on takes the shared slot once every occupant there has
    // actually arrived.
    final _TokenLayout drawn = layoutAtDrawn(drawnProgress);
    final double drawnSize = drawn.size;
    final double drawnLeft = drawn.center.dx - drawnSize / 2;
    final double drawnTop = drawn.center.dy - drawnSize / 2;

    final Widget drawnToken = Semantics(
      key: Key('token-$seat-$tokenIndex'),
      identifier: 'cell-${cell.col}-${cell.row}',
      sortKey: tokenSortKey,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: _tokenBorderDecoration(drawnSize),
        // Rule 2: every token carries its seat's shape, centred, at half the
        // drawn disc's diameter, in every state this disc is ever drawn in
        // -- yard, track, home column, finished, mid-travel, mid-capture --
        // since all of those share this one `token` widget. C-600 D2: a disc
        // drawn in a shared slot (smaller than the one-seat fan, read from
        // [layoutAtDrawn] so a token mid-travel keeps the fan's mark) carries
        // the mark at 0.62 so it still clears SeatMark's 6 dp floor.
        child: CustomPaint(
          painter: _TokenBodyPainter(seat: LudoColors.seats[seat]),
          child: Center(
            child: SeatMark(
              seat: seat,
              size: drawnSize * (drawnSize < cellSize * 0.7 ? 0.62 : 0.5),
            ),
          ),
        ),
      ),
    );

    // A retired seat's pieces stay where the engine left them, drawn at the
    // same fade the yard of an absent seat gets.
    final Widget token = widget.retiredSeats.contains(seat)
        ? Opacity(opacity: _kAbsentSeatFade, child: drawnToken)
        : drawnToken;

    final _FlyingCapture? flying = _flying;
    if (flying != null && flying.seat == seat && flying.token == tokenIndex) {
      // Rule 4: this token stayed drawn on its own old square until the
      // mover's last step landed; now it flies home in a straight line.
      // `drawnLeft`/`drawnTop` here are truth's yard slot -- the capture
      // already cleared this pair's override in `_onMoveArrived`, so
      // `_drawnProgress` fell back to truth, which is already -1.
      // The flight starts at the centre [_tokenLayout] gives the old
      // square, in a box the size of the disc that is flying. Through
      // [layoutAtDrawn] for the same reason the disc itself reads it: by
      // the time this flight starts, this token's own drawn position has
      // already moved on (to -1 above), so it is never mistaken for still
      // occupying the old square it is departing, shared slot or not.
      final _TokenLayout fromLayout = layoutAtDrawn(flying.fromProgress);
      final double fromLeft = fromLayout.center.dx - drawnSize / 2;
      final double fromTop = fromLayout.center.dy - drawnSize / 2;
      layer.add(
        _CaptureFlight(
          key: Key('board-capture-flight-$seat-$tokenIndex'),
          from: Offset(fromLeft, fromTop),
          to: Offset(drawnLeft, drawnTop),
          size: drawnSize,
          cellSize: cellSize,
          duration: kCaptureFlightDuration,
          reducedDuration: kCaptureFlightDurationReduced,
          onArrived: () => _handleCaptureArrived(seat, tokenIndex),
          flashKey: isMine
              ? Key('board-captured-flash-$seat-$tokenIndex')
              : null,
          child: token,
        ),
      );
    } else if (shakingHere) {
      layer.add(
        Positioned(
          left: drawnLeft,
          top: drawnTop,
          width: drawnSize,
          height: drawnSize,
          child: _ShakeOnce(
            key: Key('board-token-shake-$seat-$tokenIndex'),
            size: drawnSize,
            child: token,
          ),
        ),
      );
    } else if (liftedHere) {
      // C-422 D4/D5: a state, not a tween -- scaled 1.18x about its own
      // centre with a soft drop shadow 2dp down, present at full strength
      // from the very first frame the key exists, reduced motion or not
      // (D5: "may ease in", never required to). The shadow's offset is a
      // fixed logical `Offset`, not run through Directionality, so it
      // reads the same in Arabic: light comes from above in both locales.
      // `drawnLeft`/`drawnTop`/`drawnSize` are truth's own box, unchanged
      // by the lift -- only the paint inside it scales, so neither layout
      // nor the hit target above moves.
      layer.add(
        Positioned(
          left: drawnLeft,
          top: drawnTop,
          width: drawnSize,
          height: drawnSize,
          child: KeyedSubtree(
            key: Key('board-token-lifted-$seat-$tokenIndex'),
            child: Transform.scale(
              scale: 1.18,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: LudoColors.ink.withValues(alpha: 0.35),
                      blurRadius: drawnSize * 0.18,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: token,
              ),
            ),
          ),
        ),
      );
    } else {
      final String tokenKey = _key(seat, tokenIndex);
      Widget resting = token;
      final int? launchSerial = _yardLaunches[tokenKey];
      if (launchSerial != null) {
        resting = YardLaunchPop(
          key: Key('board-yard-launch-pop-$seat-$tokenIndex'),
          restart: launchSerial,
          onDone: () => _endYardLaunch(seat, tokenIndex),
          child: resting,
        );
      }
      final int? recoilSerial = _captureRecoils[tokenKey];
      if (recoilSerial != null) {
        resting = CaptureRecoil(
          key: Key('board-capture-recoil-$seat-$tokenIndex'),
          seatColor: LudoColors.seats[seat],
          restart: recoilSerial,
          onDone: () => _endCaptureRecoil(seat, tokenIndex),
          child: resting,
        );
      }
      final int? bumpSerial = _yardBumps[tokenKey];
      if (bumpSerial != null) {
        resting = YardLandingBump(
          key: Key('board-yard-bump-$seat-$tokenIndex'),
          seatColor: LudoColors.seats[seat],
          restart: bumpSerial,
          onDone: () => _endYardBump(seat, tokenIndex),
          child: resting,
        );
      }
      // Keyed so an effect wrapper below keeps its state when another
      // token's entry in this layer comes or goes.
      layer.add(
        Positioned(
          key: Key('board-token-slot-$seat-$tokenIndex'),
          left: drawnLeft,
          top: drawnTop,
          width: drawnSize,
          height: drawnSize,
          child: resting,
        ),
      );
    }

    return layer;
  }

  void _endCaptureShockwave(int seat, int token) {
    if (!mounted) {
      return;
    }
    if (_captureShockwaves.remove(_key(seat, token)) != null) {
      setState(() {});
    }
  }

  void _endCaptureRecoil(int seat, int token) {
    if (!mounted) {
      return;
    }
    if (_captureRecoils.remove(_key(seat, token)) != null) {
      setState(() {});
    }
  }

  void _endYardBump(int seat, int token) {
    if (!mounted) {
      return;
    }
    if (_yardBumps.remove(_key(seat, token)) != null) {
      setState(() {});
    }
  }

  void _endYardLaunch(int seat, int token) {
    if (!mounted) {
      return;
    }
    if (_yardLaunches.remove(_key(seat, token)) != null) {
      setState(() {});
    }
  }

  void _endHomeCrown(int seat, int token) {
    if (!mounted) {
      return;
    }
    if (_homeCrowns.remove(_key(seat, token)) != null) {
      setState(() {});
    }
  }

  void _endHomeCountTick(int seat) {
    if (!mounted) {
      return;
    }
    if (_homeCountTicks.remove(seat) != null) {
      setState(() {});
    }
  }

  void _endFlashLinger(int seat, int token) {
    if (!mounted) {
      return;
    }
    setState(() {
      _flashLinger.remove(_key(seat, token));
    });
  }

  void _endBurst(int seat, int token) {
    if (!mounted) {
      return;
    }
    setState(() {
      _bursts.remove(_key(seat, token));
    });
  }

  /// The number of discs [seat] shows finished right now: the drawn ones, so
  /// the count changes on the frame a disc lands, not before.
  int _drawnFinishedCount(int seat) {
    var count = 0;
    for (var token = 0; token < 4; token++) {
      if (_drawnProgress(seat, token) == 57) {
        count++;
      }
    }
    return count;
  }

  /// X190: a round badge with the number of finished discs beside each
  /// seat's stack, inside the seat's region, for every seat in play with at
  /// least one. Drawn above the discs, under IgnorePointer so a tap lands on
  /// the board, and out of semantics: the board has no words of its own.
  Widget _finishedCounts(double cellSize) {
    final int quarters = viewQuarters(widget.mySeat);
    final bool reduced = MediaQuery.disableAnimationsOf(context);
    final double size = cellSize * _kCountSize;
    final List<Widget> badges = <Widget>[];
    for (final int seat in widget.seatsInPlay) {
      final int count = _drawnFinishedCount(seat);
      if (count == 0) {
        continue;
      }
      final Offset centre = _centreSpot(
        seat: seat,
        quarters: quarters,
        cellSize: cellSize,
        u: _kCountU,
        v: _kCountV,
      );
      badges.add(
        Positioned(
          key: ValueKey<String>('board-finished-count-slot-$seat'),
          left: centre.dx - size / 2,
          top: centre.dy - size / 2,
          width: size,
          height: size,
          child: ExcludeSemantics(
            child: TweenAnimationBuilder<double>(
              key: ValueKey<int>(count),
              tween: Tween<double>(begin: 0.6, end: 1),
              duration: reduced
                  ? const Duration(milliseconds: 60)
                  : const Duration(milliseconds: 240),
              curve: Curves.easeOutBack,
              builder: (BuildContext context, double scale, Widget? child) {
                return Transform.scale(scale: scale, child: child);
              },
              child: Container(
                key: Key('board-finished-count-$seat'),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: _finishedCountFill(seat),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: LudoColors.dieFace,
                    width: size * 0.07,
                  ),
                ),
                child: Text(
                  count.toString(),
                  maxLines: 1,
                  softWrap: false,
                  textScaler: TextScaler.noScaling,
                  style: TextStyle(
                    color: LudoColors.actionOn,
                    fontFamily: kLudoFontFamily,
                    fontFamilyFallback: kLudoFontFallbacks,
                    fontSize: size * 0.62,
                    fontWeight: FontWeight.w800,
                    height: 1,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return Positioned.fill(
      child: IgnorePointer(
        child: Stack(clipBehavior: Clip.none, children: badges),
      ),
    );
  }

  /// Contract C-577: every landing mark still showing, in one always-present
  /// layer (so a mark coming or going never shifts the unkeyed layers after
  /// it, the gloat among them), above every disc, under IgnorePointer and
  /// with no Semantics. A burst per finished token (rule 1) centred on that
  /// token's drawn finished position and sized from the cell, and the fading
  /// red ring (rule 2) of a captured token of mine on its drawn yard box.
  Widget _landingMarks(double cellSize) {
    final List<Widget> marks = <Widget>[];
    final int quarters = viewQuarters(widget.mySeat);
    for (final _CaptureImpactMark mark in _captureShockwaves.values) {
      final BoardCell viewed = toView(mark.cell, quarters);
      final Offset center = Offset(
        (viewed.col + 0.5) * cellSize,
        (viewed.row + 0.5) * cellSize,
      );
      final double side = cellSize * 2.4;
      marks.add(
        Positioned(
          key: Key('board-capture-shockwave-${mark.seat}-${mark.token}-slot'),
          left: center.dx - side / 2,
          top: center.dy - side / 2,
          width: side,
          height: side,
          child: CaptureShockwave(
            key: Key('board-capture-shockwave-${mark.seat}-${mark.token}'),
            size: side,
            seatColor: LudoColors.seats[mark.seat],
            restart: mark.serial,
            onDone: () => _endCaptureShockwave(mark.seat, mark.token),
          ),
        ),
      );
    }
    for (final int seat in widget.seatsInPlay) {
      final int? countTickSerial = _homeCountTicks[seat];
      if (countTickSerial != null && _drawnFinishedCount(seat) > 0) {
        final Offset centre = _centreSpot(
          seat: seat,
          quarters: quarters,
          cellSize: cellSize,
          u: _kCountU,
          v: _kCountV,
        );
        final double tickSide = cellSize * _kCountSize * 2.0;
        marks.add(
          Positioned(
            key: Key('board-home-count-tick-$seat-slot'),
            left: centre.dx - tickSide / 2,
            top: centre.dy - tickSide / 2,
            width: tickSide,
            height: tickSide,
            child: HomeCountTick(
              key: Key('board-home-count-tick-$seat'),
              size: tickSide,
              seatColor: LudoColors.seats[seat],
              restart: countTickSerial,
              onDone: () => _endHomeCountTick(seat),
            ),
          ),
        );
      }
      for (var token = 0; token < 4; token++) {
        final int? launchSerial = _yardLaunches[_key(seat, token)];
        if (launchSerial != null) {
          final BoardCell entryCell = toView(
            cellFor(seat: seat, progress: 0),
            quarters,
          );
          final Offset center = Offset(
            (entryCell.col + 0.5) * cellSize,
            (entryCell.row + 0.5) * cellSize,
          );
          final double side = cellSize * 2.2;
          marks.add(
            Positioned(
              key: Key('board-yard-launch-burst-$seat-$token-slot'),
              left: center.dx - side / 2,
              top: center.dy - side / 2,
              width: side,
              height: side,
              child: YardLaunchBurst(
                key: Key('board-yard-launch-burst-$seat-$token'),
                size: side,
                seatColor: LudoColors.seats[seat],
                restart: launchSerial,
                onDone: () => _endYardLaunch(seat, token),
              ),
            ),
          );
        }
        final int? restart = _bursts[_key(seat, token)];
        if (restart != null) {
          final _TokenLayout at = _tokenLayout(
            seat: seat,
            tokenIndex: token,
            progress: 57,
            cellSize: cellSize,
            mySeat: widget.mySeat,
            tokens: widget.tokens,
            seatsInPlay: widget.seatsInPlay,
            progressOf: _drawnProgress,
            isCrossing: _isCrossing,
          );
          final double side = cellSize * 3.2;
          marks.add(
            Positioned(
              key: Key('board-home-burst-$seat-$token-slot'),
              left: at.center.dx - side / 2,
              top: at.center.dy - side / 2,
              width: side,
              height: side,
              child: HomeBurst(
                key: Key('board-home-burst-$seat-$token'),
                size: side,
                seatColor: LudoColors.seats[seat],
                restart: restart,
                onDone: () => _endBurst(seat, token),
              ),
            ),
          );
        }
        final int? crownSerial = _homeCrowns[_key(seat, token)];
        if (crownSerial != null) {
          final _TokenLayout at = _tokenLayout(
            seat: seat,
            tokenIndex: token,
            progress: 57,
            cellSize: cellSize,
            mySeat: widget.mySeat,
            tokens: widget.tokens,
            seatsInPlay: widget.seatsInPlay,
            progressOf: _drawnProgress,
            isCrossing: _isCrossing,
          );
          final double side = cellSize * 2.2;
          marks.add(
            Positioned(
              key: Key('board-home-crown-$seat-$token-slot'),
              left: at.center.dx - side / 2,
              top: at.center.dy - side / 2,
              width: side,
              height: side,
              child: HomeCrownSnap(
                key: Key('board-home-crown-$seat-$token'),
                size: side,
                seatColor: LudoColors.seats[seat],
                restart: crownSerial,
                onDone: () => _endHomeCrown(seat, token),
              ),
            ),
          );
        }
        if (seat == widget.mySeat && _flashLinger.contains(_key(seat, token))) {
          final _TokenLayout at = _tokenLayout(
            seat: seat,
            tokenIndex: token,
            progress: _drawnProgress(seat, token),
            cellSize: cellSize,
            mySeat: widget.mySeat,
            tokens: widget.tokens,
            seatsInPlay: widget.seatsInPlay,
            progressOf: _drawnProgress,
            isCrossing: _isCrossing,
          );
          marks.add(
            Positioned(
              key: Key('board-captured-flash-linger-$seat-$token-slot'),
              left: at.center.dx - at.size / 2,
              top: at.center.dy - at.size / 2,
              width: at.size,
              height: at.size,
              child: CapturedFlashLinger(
                key: Key('board-captured-flash-linger-$seat-$token'),
                markKey: Key('board-captured-flash-$seat-$token'),
                onDone: () => _endFlashLinger(seat, token),
              ),
            ),
          );
        }
      }
    }
    return Positioned.fill(
      child: IgnorePointer(
        child: Stack(clipBehavior: Clip.none, children: marks),
      ),
    );
  }

  /// C-471 D4. The arrow stands wholly above the legal ring, one cell
  /// wide, so a first-time player finds it. The bob is 4 dp over about
  /// 900 ms; reduced motion holds it still. The face chip sits on the
  /// arrow and grows with it.
  Widget _hintMarker(double cellSize) {
    final MoveHint? hint = widget.hint;
    final int? seat = widget.mySeat;
    if (hint == null || seat == null) {
      return const SizedBox.shrink();
    }
    final List<int>? mine = widget.tokens[seat];
    if (mine == null || hint.token < 0 || hint.token >= mine.length) {
      return const SizedBox.shrink();
    }
    final int drawnProgress = _drawnProgress(seat, hint.token);
    final _TokenLayout drawn = _tokenLayout(
      seat: seat,
      tokenIndex: hint.token,
      progress: drawnProgress,
      cellSize: cellSize,
      mySeat: seat,
      tokens: widget.tokens,
      seatsInPlay: widget.seatsInPlay,
      progressOf: _drawnProgress,
      isCrossing: _isCrossing,
    );
    final bool namesFace = widget.hintNamesFace;
    // The ring's outer edge, as _tokenLayer sizes it. The auto-move arc
    // clears that edge by 12 dp when this token carries it.
    final double ringSide =
        drawn.size * 1.7 + (widget.autoMoveToken == hint.token ? 12 : 0);
    final double ringTop = drawn.center.dy - ringSide / 2;
    final double chevronW = cellSize * _kHintArrowCells;
    final double chevronH = chevronW * 0.8;
    final double chipSide = namesFace ? chevronW * 0.8 : 0;
    final double gap = namesFace ? 2 : 0;
    final double contentH = chipSide + gap + chevronH;
    // The lowest point clears the ring by the bob's travel and the
    // outline's half stroke, so it never touches the ring (C-471 D4).
    final double clearance = _kHintBob + _hintOutlineWidth(chevronW) / 2 + 1;
    final double left = drawn.center.dx - chevronW / 2;
    final double top = ringTop - clearance - contentH;
    return Positioned(
      key: Key('board-hint-${hint.token}'),
      left: left,
      top: top,
      width: chevronW,
      height: contentH,
      child: IgnorePointer(
        child: ExcludeSemantics(
          child: _BobbingMarker(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (namesFace) _hintFaceChip(hint.face, chipSide),
                SizedBox(
                  width: chevronW,
                  height: chevronH,
                  child: CustomPaint(painter: const _HintChevronPainter()),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The small die on the marker when D1 holds more than one face
  /// (C-471 D4). The numeral is the signal, not a colour.
  Widget _hintFaceChip(int face, double side) {
    return SizedBox(
      key: Key('board-hint-face-$face'),
      width: side,
      height: side,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: LudoColors.dieFace,
          borderRadius: BorderRadius.circular(side * 0.18),
          border: Border.all(color: LudoColors.dieEdge, width: 1),
        ),
        child: Center(
          child: Text(
            face.toString(),
            textDirection: TextDirection.ltr,
            textScaler: TextScaler.noScaling,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: LudoColors.ink,
              fontSize: side * 0.62,
              fontWeight: FontWeight.w700,
              height: 1,
            ),
          ),
        ),
      ),
    );
  }

  /// The hinted face, when this picker is open on the hinted token
  /// (C-471 D4). Null leaves the bubble unchanged.
  int? _hintedPickerFace(TokenFacePick pick) {
    final MoveHint? hint = widget.hint;
    if (hint == null || hint.token != pick.token) {
      return null;
    }
    if (!pick.faces.contains(hint.face)) {
      return null;
    }
    return hint.face;
  }

  /// C-462 D5, C-508: the bubble on the drawn centre of (mySeat, token), the
  /// same layout the disc is painted at. [_chooseFacePickSpot] picks the
  /// placement that hides the fewest other tokens.
  Widget _anchoredFacePick(double cellSize) {
    final TokenFacePick pick = widget.facePick!;
    final int seat = widget.mySeat!;
    final List<int>? progresses = widget.tokens[seat];
    if (progresses == null ||
        pick.token < 0 ||
        pick.token >= progresses.length) {
      return const SizedBox.shrink();
    }
    final _TokenLayout layout = _drawnLayout(seat, pick.token, cellSize);
    final double boardSide = cellSize * 15;
    final double width = facePickerBubbleWidth(pick.faces.length);
    final double radius = layout.size / 2;

    // C-508 D2: every other drawn disc, finished ones excluded, and any
    // that shares the picked token's cell (the pointer sits on those).
    final List<_PickObstacle> others = <_PickObstacle>[];
    for (final int s in widget.seatsInPlay) {
      final List<int>? theirs = widget.tokens[s];
      if (theirs == null) {
        continue;
      }
      for (int t = 0; t < theirs.length; t++) {
        if ((s == seat && t == pick.token) || _drawnProgress(s, t) == 57) {
          continue;
        }
        final _TokenLayout other = _drawnLayout(s, t, cellSize);
        if ((other.center - layout.center).distance < cellSize / 2) {
          continue;
        }
        others.add(
          _PickObstacle(
            rect: Rect.fromCenter(
              center: other.center,
              width: other.size,
              height: other.size,
            ),
            ringedMine: s == seat && widget.legal.contains(t),
          ),
        );
      }
    }

    final _FacePickSpot spot =
        _chooseFacePickSpot(
          center: layout.center,
          radius: radius,
          width: width,
          boardSide: boardSide,
          others: others,
        ) ??
        _oldFacePickSpot(layout.center, radius, width, boardSide);
    return CustomSingleChildLayout(
      delegate: _FacePickAnchorDelegate(origin: Offset(spot.left, spot.top)),
      child: TokenFacePickerBubble(
        key: ValueKey<int>(pick.token),
        pick: pick,
        placeBelow: spot.below,
        pointerDx: layout.center.dx - spot.left,
        hintedFace: _hintedPickerFace(pick),
      ),
    );
  }

  /// The layout the disc of (seat, token) is painted with right now.
  _TokenLayout _drawnLayout(int seat, int token, double cellSize) {
    return _tokenLayout(
      seat: seat,
      tokenIndex: token,
      progress: _drawnProgress(seat, token),
      cellSize: cellSize,
      mySeat: widget.mySeat,
      tokens: widget.tokens,
      seatsInPlay: widget.seatsInPlay,
      progressOf: _drawnProgress,
      isCrossing: _isCrossing,
    );
  }

  /// The largest square that fits the constraints this widget is given. Both
  /// axes bounded picks the smaller; one axis bounded uses that axis; both
  /// unbounded has no sensible size to fall back on and renders nothing
  /// rather than an infinite board.
  static double _squareSide(BoxConstraints constraints) {
    final hasWidth = constraints.hasBoundedWidth;
    final hasHeight = constraints.hasBoundedHeight;
    double side;
    if (hasWidth && hasHeight) {
      side = math.min(constraints.maxWidth, constraints.maxHeight);
    } else if (hasWidth) {
      side = constraints.maxWidth;
    } else if (hasHeight) {
      side = constraints.maxHeight;
    } else {
      side = 0;
    }
    if (!side.isFinite || side < 0) {
      side = 0;
    }
    return side;
  }
}

/// Where the face-picker bubble goes: its top-left in the board square and
/// whether the pointer is on top (bubble below the token).
class _FacePickSpot {
  const _FacePickSpot(this.left, this.top, this.below);

  final double left;
  final double top;
  final bool below;
}

/// One drawn disc the bubble could hide (C-508 D2): its bounding square, and
/// whether it is one of my own tokens that carries a ring.
class _PickObstacle {
  const _PickObstacle({required this.rect, required this.ringedMine});

  final Rect rect;
  final bool ringedMine;
}

/// C-462 D5 as it was: above the token, below when above would cross the
/// top edge, both clamped. Kept for a board with no valid C-508 candidate.
_FacePickSpot _oldFacePickSpot(
  Offset center,
  double radius,
  double width,
  double boardSide,
) {
  final double aboveTop =
      center.dy - radius - kFacePickerTipGap - kFacePickerBubbleHeight;
  final bool below = aboveTop < 0;
  final double rawTop = below
      ? center.dy + radius + kFacePickerTipGap
      : aboveTop;
  return _FacePickSpot(
    _clampOrigin(center.dx - width / 2, width, boardSide),
    _clampOrigin(rawTop, kFacePickerBubbleHeight, boardSide),
    below,
  );
}

/// C-508 D1, D3: the candidate that covers the fewest of my ringed tokens,
/// then the fewest of any other, then comes first. Order: above centre,
/// above toward the board centre, above away, then the same three below.
/// Null when no candidate fits the board.
_FacePickSpot? _chooseFacePickSpot({
  required Offset center,
  required double radius,
  required double width,
  required double boardSide,
  required List<_PickObstacle> others,
}) {
  const double h = kFacePickerBubbleHeight;
  const double m = kSpace2 + kFacePickerPointerHalfWidth;
  final double slidRight = center.dx - m;
  final double slidLeft = center.dx - (width - m);
  final bool leftHalf = center.dx < boardSide / 2;
  final List<double> lefts = <double>[
    center.dx - width / 2,
    leftHalf ? slidRight : slidLeft,
    leftHalf ? slidLeft : slidRight,
  ].map((double l) => _clampOrigin(l, width, boardSide)).toList();

  final double aboveTop = center.dy - radius - kFacePickerTipGap - h;
  final double belowTop = center.dy + radius + kFacePickerTipGap;
  final List<(bool, double)> verticals = <(bool, double)>[
    if (aboveTop >= 0) (false, aboveTop),
    if (belowTop + h <= boardSide) (true, belowTop),
  ];

  _FacePickSpot? best;
  int bestA = 0;
  int bestB = 0;
  for (final (bool below, double top) in verticals) {
    final Set<double> seen = <double>{};
    for (final double left in lefts) {
      if (!seen.add(left)) {
        continue;
      }
      final Rect rect = Rect.fromLTWH(left, top, width, h);
      int a = 0;
      int b = 0;
      for (final _PickObstacle o in others) {
        if (!rect.overlaps(o.rect)) {
          continue;
        }
        if (o.ringedMine) {
          a++;
        } else {
          b++;
        }
      }
      if (best == null || a < bestA || (a == bestA && b < bestB)) {
        best = _FacePickSpot(left, top, below);
        bestA = a;
        bestB = b;
      }
    }
  }
  return best;
}

/// Puts the face-picker bubble at the origin [_chooseFacePickSpot] chose
/// (C-462 D5, C-508 D1). It does not centre or clamp the child again.
class _FacePickAnchorDelegate extends SingleChildLayoutDelegate {
  _FacePickAnchorDelegate({required this.origin});

  final Offset origin;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    return BoxConstraints(
      maxWidth: constraints.maxWidth,
      maxHeight: constraints.maxHeight,
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) => origin;

  @override
  bool shouldRelayout(covariant _FacePickAnchorDelegate oldDelegate) {
    return oldDelegate.origin != origin;
  }
}

/// Puts [SafeCuePill] on the destination cell: centred above the cell,
/// below it when that cell is in the top row of the viewed board, then
/// shifted back inside the board square. C-384 S3.
class _AnchoredSafeCue extends StatelessWidget {
  const _AnchoredSafeCue({
    required this.cue,
    required this.cellSize,
    required this.mySeat,
  });

  final SafeCue cue;
  final double cellSize;
  final int? mySeat;

  @override
  Widget build(BuildContext context) {
    final BoardCell viewed = toView(
      cellFor(seat: cue.seat, progress: cue.progress),
      viewQuarters(mySeat),
    );
    return CustomSingleChildLayout(
      delegate: _SafeCueAnchorDelegate(cell: viewed, cellSize: cellSize),
      child: SafeCuePill(cue: cue),
    );
  }
}

class _SafeCueAnchorDelegate extends SingleChildLayoutDelegate {
  _SafeCueAnchorDelegate({required this.cell, required this.cellSize});

  final BoardCell cell;
  final double cellSize;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    return BoxConstraints(
      maxWidth: constraints.maxWidth,
      maxHeight: constraints.maxHeight,
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final double gap = math.max(1.0, cellSize * 0.08);
    final double centerX = (cell.col + 0.5) * cellSize;
    final double rawLeft = centerX - childSize.width / 2;
    final double rawTop = cell.row == 0
        ? (cell.row + 1) * cellSize + gap
        : cell.row * cellSize - childSize.height - gap;
    return Offset(
      _clampOrigin(rawLeft, childSize.width, size.width),
      _clampOrigin(rawTop, childSize.height, size.height),
    );
  }

  @override
  bool shouldRelayout(covariant _SafeCueAnchorDelegate oldDelegate) {
    return oldDelegate.cell != cell || oldDelegate.cellSize != cellSize;
  }
}

/// Keeps a child of [childExtent] inside 0..[boardExtent]. A child that
/// is itself wider or taller than the board is pinned to the origin;
/// the pill scales down before that happens.
double _clampOrigin(double origin, double childExtent, double boardExtent) {
  final double room = boardExtent - childExtent;
  if (room <= 0) {
    return 0;
  }
  final double inset = math.min(1.0, room / 2);
  final double maxOrigin = boardExtent - childExtent - inset;
  if (origin < inset) {
    return inset;
  }
  if (origin > maxOrigin) {
    return maxOrigin;
  }
  return origin;
}

/// The star mark on each of the eight safe squares (RULES.md 1.3, contract
/// C-241), one per entry of [safeTrackSquares]. Painted above the board
/// painter and below every token layer so a token standing on a safe
/// square is never hidden under its own star, and wrapped in
/// [IgnorePointer] so the mark never answers a tap meant for the token on
/// it: a legal tap on a token that happens to sit on a safe square must
/// still resolve to exactly one move.
List<Widget> _safeSquareMarks(double cellSize, int? mySeat) {
  final int quarters = viewQuarters(mySeat);
  return <Widget>[
    for (final int absolute in safeTrackSquares)
      Positioned(
        key: Key('board-safe-$absolute'),
        left: toView(safeSquareCell(absolute), quarters).col * cellSize,
        top: toView(safeSquareCell(absolute), quarters).row * cellSize,
        width: cellSize,
        height: cellSize,
        child: IgnorePointer(
          child: Center(
            child: FractionallySizedBox(
              widthFactor: 0.7,
              heightFactor: 0.7,
              child: CustomPaint(
                painter: _StarPainter(
                  color: _entrySquares.contains(absolute)
                      ? LudoColors.paperElevated
                      : LudoColors.inkMuted,
                ),
              ),
            ),
          ),
        ),
      ),
  ];
}

/// One (seat, tokenIndex) group of [mySeat]'s tokens sharing a board cell,
/// used only to resolve a tap: `center` is that cell's pixel centre, and
/// `indices` is every token index of mine sitting on it, sorted ascending.
class _CellGroup {
  const _CellGroup({required this.center, required this.indices});

  final Offset center;
  final List<int> indices;
}

/// One truth change between two builds' `tokens`, before it has been
/// classified -- contract C-252 rule 2's raw material. `oldP`/`newP` are
/// that one token's progress before and after.
class _TokenDiff {
  const _TokenDiff({
    required this.seat,
    required this.token,
    required this.oldP,
    required this.newP,
  });

  final int seat;
  final int token;
  final int oldP;
  final int newP;
}

/// One move a board plays back: a mover (`seat`, `token`) travelling from
/// `oldProgress` to `newProgress`, plus the captured token it took, if any.
/// Built once per [_TokenDiff] pair that rule 2 accepts and never mutated;
/// `_LudoBoardState` tracks progress through it with its own fields.
class _Move {
  const _Move({
    required this.seat,
    required this.token,
    required this.oldProgress,
    required this.newProgress,
    this.capturedSeat,
    this.capturedToken,
    this.capturedOldProgress,
    this.captureOnly = false,
  });

  /// C-742: true for a capture seen with no mover in the same diff. Its
  /// `seat`/`token` name the victim and it has no steps of its own.
  final bool captureOnly;

  final int seat;
  final int token;
  final int oldProgress;
  final int newProgress;
  final int? capturedSeat;
  final int? capturedToken;
  final int? capturedOldProgress;
}

/// A captured token currently flying home: which one, and the progress its
/// old square was at -- the flight's visual starting point, contract C-252
/// rule 4. `_LudoBoardState` holds at most one at a time.
class _FlyingCapture {
  const _FlyingCapture({
    required this.seat,
    required this.token,
    required this.fromProgress,
  });

  final int seat;
  final int token;
  final int fromProgress;
}

/// Active capture shockwave positioned on the struck board square.
class _CaptureImpactMark {
  const _CaptureImpactMark({
    required this.seat,
    required this.token,
    required this.cell,
    required this.serial,
  });

  final int seat;
  final int token;
  final BoardCell cell;
  final int serial;
}

/// The captured token's flight home, contract C-252 rule 4: follows a visible
/// parabolic arc from [from] to [to] over [duration] in full motion and a
/// straight line over [reducedDuration] under reduced motion, reporting back
/// through [onArrived] once on landing.
class _CaptureFlight extends StatefulWidget {
  const _CaptureFlight({
    super.key,
    required this.from,
    required this.to,
    required this.size,
    required this.cellSize,
    required this.duration,
    required this.reducedDuration,
    required this.onArrived,
    required this.child,
    this.flashKey,
  });

  /// Contract C-577 rule 2: when non-null the flying disc carries the red
  /// flash under this key (mine only; null leaves the flight as it was).
  final Key? flashKey;

  final Offset from;
  final Offset to;
  final double size;
  final double cellSize;
  final Duration duration;
  final Duration reducedDuration;
  final VoidCallback onArrived;
  final Widget child;

  @override
  State<_CaptureFlight> createState() => _CaptureFlightState();
}

class _CaptureFlightState extends State<_CaptureFlight>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _started = false;
  bool _reduced = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.duration)
      ..addStatusListener(_handleStatus);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    if (_started) {
      return;
    }
    _started = true;
    _controller.duration = _reduced ? widget.reducedDuration : widget.duration;
    _controller.forward();
  }

  void _handleStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      widget.onArrived();
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_handleStatus);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final Offset at = captureArcOffset(
          from: widget.from,
          to: widget.to,
          t: _controller.value,
          cellSize: widget.cellSize,
          reduced: _reduced,
        );
        final double arcScale = captureArcScale(
          _controller.value,
          reduced: _reduced,
        );
        final Widget disc = arcScale == 1.0
            ? widget.child
            : Transform.scale(scale: arcScale, child: widget.child);
        final Key? flashKey = widget.flashKey;
        return Positioned(
          left: at.dx,
          top: at.dy,
          width: widget.size,
          height: widget.size,
          child: flashKey == null
              ? disc
              : Stack(
                  fit: StackFit.expand,
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    disc,
                    CapturedFlashMark.inFlight(
                      key: flashKey,
                      u: _controller.value,
                    ),
                  ],
                ),
        );
      },
    );
  }
}

/// The 300ms horizontal shake an illegal tap gets. Plays once from the
/// moment it is built (this widget only exists in the tree for the
/// duration of the shake; see `board-token-shake-S-I` in C-223's key
/// table) and holds still under reduced motion, per the same rule the die
/// and the legal ring follow: meaning stays, motion goes. Held still it
/// wears a [RefusalMark] instead (C-520 D3).
class _ShakeOnce extends StatelessWidget {
  const _ShakeOnce({super.key, required this.size, required this.child});

  final double size;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final bool reduced = MediaQuery.disableAnimationsOf(context);
    if (reduced) {
      // C-520 D3: still, and marked for as long as the board keeps this
      // widget in the tree (300 ms, restarted by a second refused tap).
      return Stack(
        fit: StackFit.expand,
        children: <Widget>[
          child,
          const RefusalMark(shape: BoxShape.circle),
        ],
      );
    }
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 300),
      curve: Curves.linear,
      builder: (context, t, staticChild) {
        final double dx = math.sin(t * math.pi * 4) * size * 0.18 * (1 - t);
        return Transform.translate(offset: Offset(dx, 0), child: staticChild);
      },
      child: child,
    );
  }
}

/// C-471 D4: 4 dp up and down, one cycle about 900 ms. Reduced motion
/// holds the marker at rest. The shape is the signal; the colour matches
/// the legal ring.
class _BobbingMarker extends StatefulWidget {
  const _BobbingMarker({required this.child});

  final Widget child;

  @override
  State<_BobbingMarker> createState() => _BobbingMarkerState();
}

class _BobbingMarkerState extends State<_BobbingMarker>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool? _reduced;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool reduced = MediaQuery.disableAnimationsOf(context);
    if (reduced == _reduced) {
      return;
    }
    _reduced = reduced;
    if (reduced) {
      _controller.stop();
      _controller.value = 0;
    } else {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (BuildContext context, Widget? child) {
        final double dy = _reduced == true
            ? 0
            : math.sin(_controller.value * math.pi * 2) * _kHintBob;
        return Transform.translate(offset: Offset(0, dy), child: child);
      },
      child: widget.child,
    );
  }
}

/// The marker's arrow is this many cells wide (C-471 D4).
const double _kHintArrowCells = 1.0;

/// Travel of the marker's bob, up and down (C-471 D4).
const double _kHintBob = 4;

double _hintOutlineWidth(double arrowWidth) => math.max(2.0, arrowWidth * 0.14);

class _HintChevronPainter extends CustomPainter {
  const _HintChevronPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    final Path path = Path()
      ..moveTo(0, h * 0.08)
      ..lineTo(w * 0.5, h * 0.92)
      ..lineTo(w, h * 0.08)
      ..lineTo(w * 0.72, h * 0.08)
      ..lineTo(w * 0.5, h * 0.52)
      ..lineTo(w * 0.28, h * 0.08)
      ..close();
    // C-471 D4: the outline is the paintbox near-white, not a new hex.
    canvas.drawPath(
      path,
      Paint()
        ..color = LudoColors.actionOn
        ..style = PaintingStyle.stroke
        ..strokeWidth = _hintOutlineWidth(w)
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawPath(path, Paint()..color = LudoColors.success);
  }

  @override
  bool shouldRepaint(covariant _HintChevronPainter oldDelegate) => false;
}

/// The pulsing ring behind a legal or unique-legal-hold token: stroke width
/// and opacity breathe over [period], a full cycle. Reduced motion holds it
/// static and thicker instead of stopping it from drawing at all -- the
/// legality it marks is still true, only the motion that says so goes.
class _PulsingRing extends StatefulWidget {
  const _PulsingRing({required this.period});

  final Duration period;

  @override
  State<_PulsingRing> createState() => _PulsingRingState();
}

class _PulsingRingState extends State<_PulsingRing>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool? _reduced;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.period);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool reduced = MediaQuery.disableAnimationsOf(context);
    if (reduced != _reduced) {
      _reduced = reduced;
      if (reduced) {
        _controller.stop();
        _controller.value = 1;
      } else {
        _controller.repeat(reverse: true);
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool reduced = _reduced ?? false;
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _RingPainter(
            color: LudoColors.success,
            reduced: reduced,
            animation: _controller,
          ),
        ),
      ),
    );
  }
}

/// The soft glow a seat's whole yard carries while it holds the turn
/// (`board-turn-yard-S`, C-248 rule 3): a blurred stroke around the yard,
/// breathing over a fixed 1200ms period. Reduced motion holds it at its
/// brightest rather than animating -- the same rule [_PulsingRing] and the
/// shake follow: the meaning ("this is the seat to watch") stays, only the
/// motion that says so goes. This widget exists in the tree for exactly as
/// long as its seat is [LudoBoard.turnSeat]; its own [dispose] is the
/// ticker's stop, so there is nothing separate to wire for "turnSeat
/// changed" or "the board itself was removed".
class _TurnGlow extends StatefulWidget {
  const _TurnGlow({required this.color});

  final Color color;

  @override
  State<_TurnGlow> createState() => _TurnGlowState();
}

class _TurnGlowState extends State<_TurnGlow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool? _reduced;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool reduced = MediaQuery.disableAnimationsOf(context);
    if (reduced != _reduced) {
      _reduced = reduced;
      if (reduced) {
        _controller.stop();
        _controller.value = 1;
      } else {
        _controller.repeat(reverse: true);
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool reduced = _reduced ?? false;
    return RepaintBoundary(
      child: CustomPaint(
        painter: _GlowPainter(
          color: widget.color,
          reduced: reduced,
          animation: _controller,
        ),
      ),
    );
  }
}

class _GlowPainter extends CustomPainter {
  _GlowPainter({
    required this.color,
    required this.reduced,
    required this.animation,
  }) : super(repaint: animation);

  final Color color;
  final bool reduced;
  final Animation<double> animation;

  /// The opacity and blur the glow paints with right now: read from the
  /// animation at paint time, so the breathing never needs a widget rebuild.
  double get opacity => reduced ? 0.55 : 0.2 + 0.35 * animation.value;
  double get blurSigma => reduced ? 10.0 : 6.0 + 8.0 * animation.value;

  @override
  void paint(Canvas canvas, Size size) {
    final double stroke = size.shortestSide * 0.06;
    final Rect rect = (Offset.zero & size).deflate(stroke);
    final Paint glow = Paint()
      ..color = color.withValues(alpha: opacity)
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, blurSigma);
    canvas.drawRect(rect, glow);
  }

  @override
  bool shouldRepaint(covariant _GlowPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.reduced != reduced ||
      oldDelegate.animation != animation;
}

class _RingPainter extends CustomPainter {
  _RingPainter({
    required this.color,
    required this.reduced,
    required this.animation,
  }) : super(repaint: animation);

  final Color color;
  final bool reduced;
  final Animation<double> animation;

  /// The stroke and opacity the ring paints with right now: read from the
  /// animation at paint time, so the pulse never needs a widget rebuild.
  double get strokeWidth => reduced ? 3.5 : 2.0 + 2.0 * animation.value;
  double get opacity => reduced ? 1.0 : 0.45 + 0.55 * animation.value;

  @override
  void paint(Canvas canvas, Size size) {
    // C-604 D1: a near-white stroke 2 dp wider than the coloured band goes
    // down first, so the band carries a 1 dp light edge on both sides and
    // reads on a green seat's disc and yard as well as a white square. Both
    // strokes share one oval, deflated by half the halo, so the wider one
    // stays inside the box.
    final double haloWidth = strokeWidth + 2.0;
    final Rect rect = (Offset.zero & size).deflate(haloWidth / 2);
    canvas.drawOval(
      rect,
      Paint()
        ..color = LudoColors.actionOn.withValues(alpha: opacity)
        ..style = PaintingStyle.stroke
        ..strokeWidth = haloWidth,
    );
    canvas.drawOval(
      rect,
      Paint()
        ..color = color.withValues(alpha: opacity)
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth,
    );
  }

  @override
  bool shouldRepaint(covariant _RingPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.reduced != reduced ||
      oldDelegate.animation != animation;
}

/// The unique-legal hold's own countdown, contract C-417 D1: a stroke in
/// [LudoColors.success], starting at 12 o'clock, whose sweep is
/// `remaining * 360` degrees. [remaining] runs from 1.0 (the frame the
/// glow first appears) to 0.0 (the frame the held move is actually sent),
/// so a full circle depletes clockwise, always anchored at the top, down
/// to nothing right as the send happens -- never on a clock of its own.
/// Public with a public field because the acceptance tests for this
/// contract read [remaining] straight off the painter.
class AutoMoveArcPainter extends CustomPainter {
  const AutoMoveArcPainter({required this.remaining, this.strokeWidth = 3.0});

  final double remaining;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final double clamped = remaining.clamp(0.0, 1.0);
    if (clamped <= 0) {
      return;
    }
    // C-604 D2: the same near-white halo as the ring, same start and sweep,
    // under the green arc; the rect is deflated by half the halo.
    final double haloWidth = strokeWidth + 2.0;
    final Rect rect = (Offset.zero & size).deflate(haloWidth / 2);
    canvas.drawArc(
      rect,
      -math.pi / 2,
      clamped * 2 * math.pi,
      false,
      Paint()
        ..color = LudoColors.actionOn
        ..style = PaintingStyle.stroke
        ..strokeWidth = haloWidth
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawArc(
      rect,
      -math.pi / 2,
      clamped * 2 * math.pi,
      false,
      Paint()
        ..color = LudoColors.success
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant AutoMoveArcPainter oldDelegate) =>
      oldDelegate.remaining != remaining ||
      oldDelegate.strokeWidth != strokeWidth;
}

/// Hosts [AutoMoveArcPainter]'s own clock: one [AnimationController] of
/// [kAutoMoveHold], started once on this element's first frame and never
/// again -- a rebuild of the board, a new frame under the same decision, a
/// locale or text-scale change all reuse this same State (it lives inside
/// the `board-automove-glow-S-T` `KeyedSubtree`, which does not get torn
/// down for any of those), so none of them restarts the arc. Only a new
/// decision -- the glow key leaving the tree and a fresh one appearing --
/// tears this element down and the next one starts fresh at 1.0, exactly
/// contract C-417 D2's own "a new decision starts a new arc at 1.0".
///
/// D3: under `MediaQuery.disableAnimationsOf`, [remaining] does not track
/// the controller's own interpolated value -- it holds at 1.0, 2/3 and
/// 1/3 for the 500ms spans starting at 0, 500 and 1000ms after this
/// widget's first frame, then 0.0 once the controller completes at
/// [kAutoMoveHold], read off the controller's own elapsed duration in
/// whole milliseconds rather than its fractional `value`, so the three
/// held readings land on the exact fractions the contract names rather
/// than whatever a `1/1500` division happens to round to.
class _AutoMoveArc extends StatefulWidget {
  const _AutoMoveArc();

  @override
  State<_AutoMoveArc> createState() => _AutoMoveArcState();
}

class _AutoMoveArcState extends State<_AutoMoveArc>
    with SingleTickerProviderStateMixin {
  static const List<double> _reducedSteps = <double>[1.0, 2 / 3, 1 / 3, 0.0];

  late final AnimationController _controller;
  bool _reduced = false;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: kAutoMoveHold);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    if (!_started) {
      _started = true;
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  double get _remaining {
    if (!_reduced) {
      return 1.0 - _controller.value;
    }
    final int elapsedMs = _controller.lastElapsedDuration?.inMilliseconds ?? 0;
    final int step = (elapsedMs ~/ 500).clamp(0, _reducedSteps.length - 1);
    return _reducedSteps[step];
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          return CustomPaint(
            painter: AutoMoveArcPainter(remaining: _remaining),
          );
        },
      ),
    );
  }
}

/// A plain five-point star, point up, filling a disc of radius
/// `min(size.width, size.height) / 2` -- the safe-square mark itself. Shape
/// carries the meaning (doctrine P9): the star alone says "safe", the
/// entry square's paper-coloured fill under four of them is only the extra
/// signal. Ten vertices at 36 degree steps starting straight up, alternating
/// the outer radius with an inner radius at the classic 0.382 ratio of a
/// regular pentagram -- the same arithmetic a pencil-and-compass star uses,
/// not ten hand-placed points.
class _StarPainter extends CustomPainter {
  const _StarPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final Offset center = Offset(size.width / 2, size.height / 2);
    final double outerRadius = math.min(size.width, size.height) / 2;
    final double innerRadius = outerRadius * 0.382;
    final Path path = Path();
    for (var point = 0; point < 10; point++) {
      final double radius = point.isEven ? outerRadius : innerRadius;
      final double angle = -math.pi / 2 + point * math.pi / 5;
      final double x = center.dx + radius * math.cos(angle);
      final double y = center.dy + radius * math.sin(angle);
      if (point == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    path.close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _StarPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// How much of its colour a seat that is not in play keeps: yard, home
/// column and entry square all use it. C-248 rule 4, C-600 D1.
/// The word for a finishing place, 1 based: first to fourth. Anything past
/// four reads as fourth, the last seat a table has.
String placeWord(AppLocalizations loc, int place) {
  switch (place) {
    case 1:
      return loc.placeFirst;
    case 2:
      return loc.placeSecond;
    case 3:
      return loc.placeThird;
    default:
      return loc.placeFourth;
  }
}

/// The host's away mark is a tap target at least this wide and tall (doctrine
/// P9), whatever size the chip draws the icon at.
const double _kAwayTapTarget = 48;

const double _kAbsentSeatFade = 0.35;

/// Paints the static board: the four yards, the shared track, the four home
/// columns and the centre home. None of this determines where a token goes;
/// it is drawn from the same [cellFor] a token uses, so the background and
/// the tokens can never show a track that disagrees with each other.
///
/// A yard is a solid band of its seat colour round a light panel with four
/// marked token wells; grid lines exist only round the track and home-column
/// cells; the centre is four triangles, one per seat, pointing at the middle.
/// C-639.
///
/// Seat fills and board inks come from [LudoColors]: one paintbox with theme.
class _BoardPainter extends CustomPainter {
  const _BoardPainter({required this.seatsInPlay, this.mySeat});

  /// Which seats are playing, same list [LudoBoard] was given. A seat not
  /// in it gets its yard, arm and home triangle muted -- C-248 rule 4, the
  /// one default change this contract makes: today's drawing painted every
  /// yard the same whether or not anyone sat there.
  final List<int> seatsInPlay;

  /// The seat this board is drawn for. Null is today's unrotated layout.
  final int? mySeat;

  @override
  void paint(Canvas canvas, Size size) {
    final cellSize = size.width / 15;
    final int quarters = viewQuarters(mySeat);

    canvas.drawRect(Offset.zero & size, Paint()..color = LudoColors.dieFace);

    for (var seat = 0; seat < 4; seat++) {
      _paintYard(canvas, cellSize, quarters, seat);
    }

    for (var progress = 0; progress < 52; progress++) {
      final cell = toView(cellFor(seat: 0, progress: progress), quarters);
      _fillCell(canvas, cellSize, cell, LudoColors.paperElevated);
    }

    for (var seat = 0; seat < 4; seat++) {
      // C-600 D1: an arm nobody sits at is muted by the same factor as its
      // yard, so a two-player board does not show two live-looking arms.
      final double homeAlpha = seatsInPlay.contains(seat)
          ? 0.45
          : 0.45 * _kAbsentSeatFade;
      for (var progress = 52; progress <= 56; progress++) {
        final cell = toView(cellFor(seat: seat, progress: progress), quarters);
        _fillCell(canvas, cellSize, cell, LudoColors.paperElevated);
        _fillCell(
          canvas,
          cellSize,
          cell,
          LudoColors.seats[seat].withValues(alpha: homeAlpha),
        );
      }
    }

    // Each seat's own entry square, filled in that seat's colour after the
    // plain track fill above so it is not painted over. Contract C-241 rule
    // 2; the four absolute squares are 0, 13, 26, 39, one per seat.
    for (var seat = 0; seat < 4; seat++) {
      final cell = toView(cellFor(seat: seat, progress: 0), quarters);
      final double entryAlpha = seatsInPlay.contains(seat)
          ? 0.85
          : 0.85 * _kAbsentSeatFade;
      _fillCell(
        canvas,
        cellSize,
        cell,
        LudoColors.seats[seat].withValues(alpha: entryAlpha),
      );
    }

    _paintCentreHome(canvas, cellSize, quarters);
    _paintTrackOutlines(canvas, cellSize, quarters);

    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..color = LudoColors.feltDeep
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  /// One seat's yard: the solid band over the whole 6 by 6 quadrant, the
  /// light rounded panel inset half a cell, and a well under each of the four
  /// token slots. C-639 D1 to D3.
  void _paintYard(Canvas canvas, double cellSize, int quarters, int seat) {
    final BoardCell origin = yardQuadrantOrigin(seat);
    final ({int col, int row, int width, int height}) viewed = _viewBlock(
      col: origin.col,
      row: origin.row,
      width: yardQuadrantSide,
      height: yardQuadrantSide,
      quarters: quarters,
    );
    final bool inPlay = seatsInPlay.contains(seat);
    final double fade = inPlay ? 1.0 : _kAbsentSeatFade;
    final Color seatColor = LudoColors.seats[seat];

    _fillCells(
      canvas,
      cellSize,
      viewed.col,
      viewed.row,
      viewed.width,
      viewed.height,
      seatColor.withValues(alpha: fade),
    );

    final RRect panel = RRect.fromRectAndRadius(
      Rect.fromLTWH(
        (viewed.col + 0.5) * cellSize,
        (viewed.row + 0.5) * cellSize,
        (viewed.width - 1) * cellSize,
        (viewed.height - 1) * cellSize,
      ),
      Radius.circular(0.4 * cellSize),
    );
    canvas.drawRRect(panel, Paint()..color = LudoColors.dieFace);
    canvas.drawRRect(
      panel,
      Paint()..color = seatColor.withValues(alpha: 0.10 * fade),
    );

    for (var tokenIndex = 0; tokenIndex < 4; tokenIndex++) {
      final BoardCell slot = toView(
        cellFor(seat: seat, progress: -1, tokenIndex: tokenIndex),
        quarters,
      );
      final Offset centre = Offset(
        (slot.col + 0.5) * cellSize,
        (slot.row + 0.5) * cellSize,
      );
      canvas.drawCircle(
        centre,
        0.40 * cellSize,
        Paint()..color = seatColor.withValues(alpha: 0.28 * fade),
      );
      // The rim stays in the outer 0.06 of the well so the disc a token
      // draws over it never covers it.
      canvas.drawCircle(
        centre,
        0.37 * cellSize,
        Paint()
          ..color = seatColor.withValues(alpha: 0.55 * fade)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.06 * cellSize,
      );
    }
  }

  /// The centre 3 by 3 block split among the seats in play only: halves for
  /// two, thirds for three, quarters for four. Each region is in the colour of
  /// the seat whose pieces enter it, on the side its home column runs into,
  /// and a seat that is not playing paints nothing here. The regions come from
  /// [centreRegions], the same ones the finished stacks stand in.
  void _paintCentreHome(Canvas canvas, double cellSize, int quarters) {
    final Map<int, List<Offset>> regions = centreRegions(
      seatsInPlay: seatsInPlay,
      quarters: quarters,
      cellSize: cellSize,
    );
    final Paint divider = Paint()
      ..color = LudoColors.dieFace
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final MapEntry<int, List<Offset>> region in regions.entries) {
      final Path path = Path()..addPolygon(region.value, true);
      canvas.drawPath(path, Paint()..color = LudoColors.dieFace);
      canvas.drawPath(path, Paint()..color = LudoColors.seats[region.key]);
      canvas.drawPath(path, divider);
    }
  }

  /// A 1 px outline round each of the 52 track cells and the 20 home-column
  /// cells, and nowhere else. An edge two cells share is drawn once, so the
  /// line is the same strength everywhere. C-639 D4.
  void _paintTrackOutlines(Canvas canvas, double cellSize, int quarters) {
    final Set<int> horizontal = <int>{};
    final Set<int> vertical = <int>{};
    void outline(BoardCell cell) {
      final BoardCell v = toView(cell, quarters);
      horizontal
        ..add(v.row * 16 + v.col)
        ..add((v.row + 1) * 16 + v.col);
      vertical
        ..add(v.row * 16 + v.col)
        ..add(v.row * 16 + v.col + 1);
    }

    for (var progress = 0; progress < 52; progress++) {
      outline(cellFor(seat: 0, progress: progress));
    }
    for (var seat = 0; seat < 4; seat++) {
      for (var progress = 52; progress <= 56; progress++) {
        outline(cellFor(seat: seat, progress: progress));
      }
    }

    final Path lines = Path();
    for (final int key in horizontal) {
      final double x = (key % 16) * cellSize;
      final double y = (key ~/ 16) * cellSize;
      lines
        ..moveTo(x, y)
        ..lineTo(x + cellSize, y);
    }
    for (final int key in vertical) {
      final double x = (key % 16) * cellSize;
      final double y = (key ~/ 16) * cellSize;
      lines
        ..moveTo(x, y)
        ..lineTo(x, y + cellSize);
    }
    canvas.drawPath(
      lines,
      Paint()
        ..color = LudoColors.inkMuted.withValues(alpha: 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  void _fillCell(Canvas canvas, double cellSize, BoardCell cell, Color color) {
    _fillCells(canvas, cellSize, cell.col, cell.row, 1, 1, color);
  }

  void _fillCells(
    Canvas canvas,
    double cellSize,
    int col,
    int row,
    int width,
    int height,
    Color color,
  ) {
    canvas.drawRect(
      Rect.fromLTWH(
        col * cellSize,
        row * cellSize,
        width * cellSize,
        height * cellSize,
      ),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(covariant _BoardPainter oldDelegate) =>
      oldDelegate.mySeat != mySeat ||
      !_sameSeats(oldDelegate.seatsInPlay, seatsInPlay);
}

/// How long the speaker's name chip takes to swell, and to settle back.
/// C-500 D6.
const Duration _kChipPopUp = Duration(milliseconds: 120);
const Duration _kChipPopDown = Duration(milliseconds: 180);
const double _kChipPopPeak = 1.15;

/// Scales its child from 1.0 to 1.15 (easeOut) and back to 1.0 (easeIn) once
/// whenever [serial] is one it has not shown. The root is always a
/// `Transform.scale` keyed `board-chip-pop-<seat>`, at 1.0 when idle. Under
/// `MediaQuery.disableAnimations` it never scales: the line in the header
/// band carries the meaning. The scale is anchored on the chip's outer edge
/// ([fromTop]: top-centre, else bottom-centre) because the chip sits flush on
/// the board's edge and the board clips, so it grows inward. C-500 D6.
class _ChipPop extends StatefulWidget {
  const _ChipPop({
    required this.seat,
    required this.fromTop,
    required this.serial,
    required this.child,
  });

  final int seat;
  final bool fromTop;
  final int? serial;
  final Widget child;

  @override
  State<_ChipPop> createState() => _ChipPopState();
}

class _ChipPopState extends State<_ChipPop>
    with SingleTickerProviderStateMixin {
  late final AnimationController _clock;
  int? _shownSerial;

  @override
  void initState() {
    super.initState();
    _clock = AnimationController(
      vsync: this,
      duration: _kChipPopUp + _kChipPopDown,
    );
    _pop();
  }

  @override
  void didUpdateWidget(covariant _ChipPop oldWidget) {
    super.didUpdateWidget(oldWidget);
    _pop();
  }

  void _pop() {
    final int? serial = widget.serial;
    if (serial == null || serial == _shownSerial) {
      return;
    }
    _shownSerial = serial;
    _clock.forward(from: 0);
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  double _scaleAt(double ms) {
    final double up = _kChipPopUp.inMilliseconds.toDouble();
    final double down = _kChipPopDown.inMilliseconds.toDouble();
    if (ms <= 0 || ms >= up + down) {
      return 1;
    }
    if (ms <= up) {
      return 1 + (_kChipPopPeak - 1) * Curves.easeOut.transform(ms / up);
    }
    return 1 +
        (_kChipPopPeak - 1) * (1 - Curves.easeIn.transform((ms - up) / down));
  }

  @override
  Widget build(BuildContext context) {
    final bool reduced = MediaQuery.disableAnimationsOf(context);
    return AnimatedBuilder(
      animation: _clock,
      builder: (BuildContext context, Widget? child) {
        final double ms = _clock.value * _clock.duration!.inMilliseconds;
        return Transform.scale(
          key: Key('board-chip-pop-${widget.seat}'),
          scale: reduced ? 1 : _scaleAt(ms),
          alignment: widget.fromTop
              ? Alignment.topCenter
              : Alignment.bottomCenter,
          child: child,
        );
      },
      child: widget.child,
    );
  }
}
