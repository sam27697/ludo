// Compact match result card rendered via RepaintBoundary into a PNG for the
// end card's share action. Shows the app name, winner, seats with their
// colours and shapes (SeatMark), fairness line, and the game's verify link as
// plain text.

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;

import '../l10n/gen/app_localizations.dart';
import 'diag_log.dart';
import 'rematch_series.dart';
import 'seat_mark.dart';
import 'theme.dart';

/// One seat row drawn on [ResultShareCard].
@immutable
class ResultShareSeat {
  const ResultShareSeat({
    required this.seat,
    required this.name,
    this.place,
    this.out = false,
    this.isWinner = false,
  });

  /// Seat index `0..3`.
  final int seat;

  /// Display name resolved for this seat.
  final String name;

  /// 1-based finishing place, or null when not played out to places.
  final int? place;

  /// True for a seat retired from the game.
  final bool out;

  /// True when this seat won the game.
  final bool isWinner;
}

/// Compact card captured into a PNG when sharing a finished game's result.
/// Uses no animations or tickers so capture output is identical under reduced
/// motion and normal motion.
class ResultShareCard extends StatelessWidget {
  const ResultShareCard({
    super.key,
    required this.verifyUrl,
    required this.seats,
    this.winnerSeat,
    this.winnerName,
    this.seatColors = LudoColors.seats,
    this.fairVerified = false,
    this.seriesGamesPlayed = 0,
    this.seriesStandings = const <SeriesStanding>[],
  });

  final String verifyUrl;
  final List<ResultShareSeat> seats;
  final int? winnerSeat;
  final String? winnerName;
  final List<Color> seatColors;

  /// True only when the device's own fairness check succeeded.
  final bool fairVerified;

  /// Optional running Sahra series state, included from game two onward.
  final int seriesGamesPlayed;
  final List<SeriesStanding> seriesStandings;

  /// Logical width of the captured card. At pixelRatio 2.0 this produces a
  /// crisp 720 px wide PNG without risking memory pressure on small devices.
  static const double cardWidth = 360;

  Color _seatColor(int seat) =>
      seatColors[seat.clamp(0, seatColors.length - 1)];

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final TextTheme textTheme = Theme.of(context).textTheme;
    final bool hasWinner = winnerSeat != null && winnerName != null;

    return SizedBox(
      key: const Key('result-share-card'),
      width: cardWidth,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: LudoColors.feltDeep,
          borderRadius: BorderRadius.circular(kRadiusControl * 1.5),
        ),
        child: Padding(
          padding: const EdgeInsets.all(kSpace3),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: LudoColors.paperElevated,
              borderRadius: BorderRadius.circular(kRadiusControl),
            ),
            child: Padding(
              padding: const EdgeInsets.all(kSpace4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          loc.appTitle,
                          key: const Key('result-share-card-app-name'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.titleMedium?.copyWith(
                            color: LudoColors.feltDeep,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (fairVerified) ...<Widget>[
                        const SizedBox(width: kSpace2),
                        Container(
                          key: const Key('result-share-card-fair-badge'),
                          padding: const EdgeInsetsDirectional.symmetric(
                            horizontal: kSpace2,
                            vertical: kSpace1,
                          ),
                          decoration: BoxDecoration(
                            color: LudoColors.paper,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: LudoColors.feltMid),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              const Icon(
                                Icons.check_circle_rounded,
                                size: 16,
                                color: LudoColors.success,
                              ),
                              const SizedBox(width: kSpace1),
                              Text(
                                loc.endFairGame,
                                style: const TextStyle(
                                  color: LudoColors.ink,
                                  fontSize: kTypeNote,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: kSpace3),
                  Container(
                    key: const Key('result-share-card-winner'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: kSpace3,
                      vertical: kSpace3,
                    ),
                    decoration: BoxDecoration(
                      color: hasWinner
                          ? LudoColors.gold.withValues(alpha: 0.16)
                          : LudoColors.paper,
                      borderRadius: BorderRadius.circular(kRadiusControl),
                      border: Border.all(
                        color: hasWinner
                            ? LudoColors.goldInk
                            : LudoColors.inkMuted.withValues(alpha: 0.25),
                        width: hasWinner ? 1.5 : 1,
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        if (hasWinner) ...<Widget>[
                          Icon(
                            Icons.emoji_events_rounded,
                            size: 24,
                            color: LudoColors.goldInk,
                          ),
                          const SizedBox(width: kSpace2),
                          Container(
                            width: 24,
                            height: 24,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: _seatColor(winnerSeat!),
                              shape: BoxShape.circle,
                            ),
                            child: SeatMark(seat: winnerSeat!, size: 13),
                          ),
                          const SizedBox(width: kSpace2),
                        ],
                        Flexible(
                          child: Text(
                            hasWinner
                                ? loc.gameOverPlayerWins(winnerName!)
                                : loc.gameOverEnded,
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.titleLarge?.copyWith(
                              color: LudoColors.ink,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (seats.isNotEmpty) ...<Widget>[
                    const SizedBox(height: kSpace3),
                    Column(
                      key: const Key('result-share-card-seats'),
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        for (final ResultShareSeat row in seats)
                          _seatRow(loc, row),
                      ],
                    ),
                  ],
                  if (seriesGamesPlayed >= 2 &&
                      seriesStandings.isNotEmpty) ...<Widget>[
                    const SizedBox(height: kSpace2),
                    _seriesSummary(loc),
                  ],
                  const SizedBox(height: kSpace3),
                  Divider(
                    height: 1,
                    color: LudoColors.inkMuted.withValues(alpha: 0.25),
                  ),
                  const SizedBox(height: kSpace2),
                  Text(
                    loc.endFairLine,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: LudoColors.inkMuted,
                      fontSize: kTypeNote,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: kSpace1),
                  Text(
                    loc.resultCardVerifyLabel,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: LudoColors.inkMuted,
                      fontSize: kTypeNote,
                    ),
                  ),
                  const SizedBox(height: kSpaceTight),
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: Text(
                      verifyUrl,
                      key: const Key('result-share-card-verify-url'),
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: LudoColors.feltDeep,
                        fontSize: kTypeCode,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _seatRow(AppLocalizations loc, ResultShareSeat row) {
    final Color seatColor = _seatColor(row.seat);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: kSpace1),
      child: Row(
        key: Key('result-share-card-seat-${row.seat}'),
        children: <Widget>[
          Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: seatColor,
              shape: BoxShape.circle,
              border: row.isWinner
                  ? Border.all(color: LudoColors.goldInk, width: 2)
                  : null,
            ),
            child: SeatMark(seat: row.seat, size: 13),
          ),
          const SizedBox(width: kSpace2),
          if (row.place != null) ...<Widget>[
            Text(
              _placeMark(row.place!),
              style: const TextStyle(
                color: LudoColors.inkMuted,
                fontWeight: FontWeight.w700,
                fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: kSpace1),
          ],
          Expanded(
            child: Text(
              row.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: LudoColors.ink,
                fontWeight: row.isWinner ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
          if (row.isWinner)
            Icon(
              Icons.emoji_events_rounded,
              size: 18,
              color: LudoColors.goldInk,
            )
          else if (row.out)
            Text(
              loc.endPlaceOut,
              style: const TextStyle(
                color: LudoColors.inkMuted,
                fontSize: kTypeNote,
                fontStyle: FontStyle.italic,
              ),
            ),
        ],
      ),
    );
  }

  Widget _seriesSummary(AppLocalizations loc) {
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: kSpace2,
        vertical: kSpace1,
      ),
      decoration: BoxDecoration(
        color: LudoColors.paper,
        borderRadius: BorderRadius.circular(kRadiusControl),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            loc.seriesScoreTitle(seriesGamesPlayed),
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: LudoColors.inkMuted,
              fontSize: kTypeNote,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: kSpace1),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: kSpace2,
            runSpacing: kSpace1,
            children: <Widget>[
              for (final SeriesStanding s in seriesStandings)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Container(
                      width: 14,
                      height: 14,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: _seatColor(s.seat),
                        shape: BoxShape.circle,
                      ),
                      child: SeatMark(seat: s.seat, size: 8),
                    ),
                    const SizedBox(width: kSpace1),
                    Text(
                      _nameAndWins(s.name, s.wins),
                      style: TextStyle(
                        color: LudoColors.ink,
                        fontSize: kTypeNote,
                        fontWeight: s.isLeader
                            ? FontWeight.w700
                            : FontWeight.w500,
                      ),
                    ),
                    if (s.isLeader) ...<Widget>[
                      const SizedBox(width: kSpaceTight),
                      Icon(
                        Icons.emoji_events_rounded,
                        size: 13,
                        color: LudoColors.goldInk,
                      ),
                    ],
                  ],
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Renders [card] inside a non-interactive [OverlayEntry] wrapped in a
/// [RepaintBoundary], captures a PNG at [pixelRatio], disposes the [ui.Image],
/// and removes the overlay entry. Returns null when no overlay is available or
/// capture fails.
Future<Uint8List?> captureResultShareCardPng(
  BuildContext context,
  Widget card, {
  double pixelRatio = 2.0,
}) async {
  final OverlayState? overlay = Overlay.maybeOf(context);
  if (overlay == null) {
    return null;
  }
  final TextDirection direction = Directionality.of(context);
  final ThemeData theme = Theme.of(context);
  final GlobalKey boundaryKey = GlobalKey();
  final Completer<void> painted = Completer<void>();
  final OverlayEntry entry = OverlayEntry(
    builder: (BuildContext overlayContext) {
      return Positioned(
        top: 0,
        left: 0,
        child: IgnorePointer(
          child: ExcludeSemantics(
            child: Opacity(
              opacity: 0.01,
              child: Material(
                type: MaterialType.transparency,
                child: Theme(
                  data: theme,
                  child: Directionality(
                    textDirection: direction,
                    child: RepaintBoundary(key: boundaryKey, child: card),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
  overlay.insert(entry);
  try {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!painted.isCompleted) {
        painted.complete();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
    await painted.future;
    final RenderObject? renderObject = boundaryKey.currentContext
        ?.findRenderObject();
    if (renderObject is! RenderRepaintBoundary) {
      return null;
    }
    final ui.Image image = await renderObject.toImage(pixelRatio: pixelRatio);
    try {
      final ByteData? byteData = await image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      return byteData?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  } catch (error, stackTrace) {
    diagW('share', 'card_capture_failed', diagError(error, stackTrace));
    return null;
  } finally {
    entry.remove();
  }
}

/// The place number before a row's name on the card, such as `1.`.
String _placeMark(int place) {
  final String mark = '$place.';
  return mark;
}

/// A player's name and win count on the card's series line.
String _nameAndWins(String name, int wins) {
  final String line = '$name $wins';
  return line;
}
