// Compact running scoreboard for a Sahra rematch sitting. Shown on the end
// card and in the rematch lobby once friends play again. Each player carries
// their seat shape (SeatMark) and colour, and the sole leader carries a trophy
// shape so leadership never relies on colour alone (doctrine P9).

import 'package:flutter/material.dart';

import '../l10n/gen/app_localizations.dart';
import 'rematch_series.dart';
import 'seat_mark.dart';
import 'theme.dart';

/// Displays the current sitting's game count and win tally per seat.
class SeriesScoreStrip extends StatelessWidget {
  const SeriesScoreStrip({
    super.key,
    required this.gamesPlayed,
    required this.standings,
    this.seatColors = LudoColors.seats,
  });

  final int gamesPlayed;
  final List<SeriesStanding> standings;
  final List<Color> seatColors;

  @override
  Widget build(BuildContext context) {
    if (gamesPlayed <= 0 || standings.isEmpty) {
      return const SizedBox.shrink();
    }
    final AppLocalizations loc = AppLocalizations.of(context);
    final bool reduced = MediaQuery.disableAnimationsOf(context);
    final Widget strip = Container(
      key: const Key('series-score-strip'),
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: kSpace3,
        vertical: kSpace2,
      ),
      decoration: BoxDecoration(
        color: LudoColors.paper,
        borderRadius: BorderRadius.circular(kRadiusControl),
        border: Border.all(color: LudoColors.feltLight.withValues(alpha: 0.45)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            loc.seriesScoreTitle(gamesPlayed),
            key: const Key('series-score-title'),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: LudoColors.inkMuted,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: kSpace2),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: kSpace2,
            runSpacing: kSpace1,
            children: <Widget>[
              for (final SeriesStanding entry in standings)
                _standingChip(context, loc, entry),
            ],
          ),
        ],
      ),
    );
    if (reduced) {
      return strip;
    }
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: kMotionShort,
      curve: Curves.easeOut,
      builder: (BuildContext context, double opacity, Widget? child) {
        return Opacity(opacity: opacity, child: child);
      },
      child: strip,
    );
  }

  Widget _standingChip(
    BuildContext context,
    AppLocalizations loc,
    SeriesStanding entry,
  ) {
    final Color seatColor =
        seatColors[entry.seat.clamp(0, seatColors.length - 1)];
    final String shownName = entry.isMine ? loc.seatYou : entry.name;
    final String spoken = entry.isLeader
        ? loc.seriesScoreLeaderEntry(shownName, entry.wins)
        : loc.seriesScoreEntry(shownName, entry.wins);
    return Semantics(
      key: Key('series-score-seat-${entry.seat}'),
      container: true,
      label: spoken,
      child: ExcludeSemantics(
        child: Container(
          padding: const EdgeInsetsDirectional.symmetric(
            horizontal: kSpace2,
            vertical: kSpace1,
          ),
          decoration: BoxDecoration(
            color: entry.isLeader
                ? LudoColors.gold.withValues(alpha: 0.16)
                : LudoColors.paperElevated,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: entry.isLeader
                  ? LudoColors.goldInk
                  : LudoColors.inkMuted.withValues(alpha: 0.25),
              width: entry.isLeader ? 1.5 : 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 20,
                height: 20,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: seatColor,
                  shape: BoxShape.circle,
                ),
                child: SeatMark(seat: entry.seat, size: 11),
              ),
              const SizedBox(width: kSpace1),
              Flexible(
                child: Text(
                  shownName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: LudoColors.ink,
                    fontWeight: entry.isMine || entry.isLeader
                        ? FontWeight.w700
                        : FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: kSpace2),
              Text(
                entry.wins.toString(),
                key: Key('series-score-wins-${entry.seat}'),
                style: TextStyle(
                  color: entry.isLeader ? LudoColors.goldInk : LudoColors.ink,
                  fontWeight: FontWeight.w800,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
              if (entry.isLeader) ...<Widget>[
                const SizedBox(width: kSpace1),
                Icon(
                  Icons.emoji_events_rounded,
                  key: Key('series-score-leader-${entry.seat}'),
                  size: 16,
                  color: LudoColors.goldInk,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
