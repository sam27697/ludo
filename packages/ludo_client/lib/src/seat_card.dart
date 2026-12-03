// C-254: the two card shapes the lobby's seat grid is built from. One
// widget per occupied seat (rule 1), one per seat nobody has taken yet
// (rule 2). Neither touches the network or a controller; both render
// exactly what they are handed.

import 'package:flutter/material.dart';

import '../l10n/gen/app_localizations.dart';
import 'country_flag.dart';
import 'net/snapshot.dart' show SeatState;
import 'seat_mark.dart';
import 'seat_names.dart';
import 'seat_origin_mark.dart';
import 'theme.dart';

/// Every card in the lobby grid is at least this tall (C-254 rule 3).
const double kSeatCardMinHeight = 56;

// C-347: the fixed-width chrome [SeatCard.build] lays its own padding,
// token disc and offline icon out with, named and exported so the lobby
// grid's own column-count measurement (`lobby_screen.dart`'s `_seatGrid`)
// reads the exact same numbers rather than guessing at them from outside.
// Nothing below changes what the card looks like; each name here is the
// literal already in [SeatCard.build], given a name.

/// The card's own horizontal padding, each side.
const double kSeatCardHorizontalPadding = kSpace2;

/// The width of the token disc's own slot at the row's start.
const double kSeatCardTokenSlotWidth = kSpace6;

/// The gap between the token disc's slot and the name.
const double kSeatCardTokenGap = kSpace1;

/// The extra gap before the name on a seat that draws an origin mark, so the
/// name starts clear of the mark's overhang.
const double kSeatCardMarkGap = 6;

/// The gap between the name and the offline icon, on a seat that shows one.
const double kSeatCardOfflineIconGap = kSpace1;

/// The offline icon's own width, on a seat that shows one.
const double kSeatCardOfflineIconWidth = kSpace5;

/// Whether [seat]'s card shows the dropped-player treatment (the muted tile,
/// the muted name and the wifi-off icon). A computer seat never does: the
/// server plays it and it has no socket to lose (docs/PROTOCOL.md section 34
/// item 1).
bool seatCardShowsOffline(SeatState seat) {
  return !seat.connected && seat.bot == null;
}

/// The width the name `Text` actually gets inside a card [cardWidth] wide,
/// once the card's own padding, the token disc's slot, the gap after it,
/// and -- on an [offline] seat -- the gap and icon before the wifi-off
/// mark are taken out. Floors at zero rather than going negative, so a
/// caller handing this straight to `TextPainter.layout`'s `maxWidth` never
/// passes it a negative number.
double seatCardNameWidth(
  double cardWidth, {
  required bool offline,
  bool marked = false,
  double flagWidth = 0,
}) {
  double width =
      cardWidth -
      (2 * kSeatCardHorizontalPadding) -
      kSeatCardTokenSlotWidth -
      kSeatCardTokenGap;
  if (marked) {
    width -= kSeatCardMarkGap;
  }
  if (offline) {
    width -= kSeatCardOfflineIconGap + kSeatCardOfflineIconWidth;
  }
  if (flagWidth > 0) {
    width -= flagWidth + kCountryFlagGap;
  }
  return width < 0 ? 0 : width;
}

/// The width a seat's flag takes beside its name in the card, 0 for a seat
/// that shows none. The flag is set at the name's own font size.
double seatCardFlagWidth(BuildContext context, SeatState seat) {
  if (countryFlagEmoji(seat.country) == null) {
    return 0;
  }
  final double fontSize =
      seatCardNameStyle(context, offline: false).fontSize ?? 14;
  return countryFlagBoxWidth(fontSize, MediaQuery.textScalerOf(context));
}

/// The style the name `Text` actually paints in: the ambient
/// `DefaultTextStyle` at [context] merged with the one override
/// [SeatCard.build] itself applies to it, the name's colour. Exposed so a
/// measurement taken outside the card (the lobby grid) uses the exact
/// style the card paints with, not a guess at it.
TextStyle seatCardNameStyle(BuildContext context, {required bool offline}) {
  final Color nameColor = offline ? LudoColors.inkMuted : LudoColors.ink;
  return DefaultTextStyle.of(context).style.merge(TextStyle(color: nameColor));
}

/// C-254 rule 1: one occupied seat. A rounded tile tinted in the seat's
/// colour with a filled token disc at its start, the player's name with
/// ellipsis, a "You" chip on the local seat, a crown on the host's seat,
/// and a dimmed, wifi-off-marked card when that seat's player has dropped.
class SeatCard extends StatelessWidget {
  const SeatCard({
    super.key,
    required this.seat,
    required this.isMine,
    required this.isHost,
    required this.youLabel,
    this.displayName,
    this.originLabel,
  });

  final SeatState seat;
  final bool isMine;
  final bool isHost;
  final String youLabel;

  /// C-536: what the card draws instead of `seat.name` when the room holds
  /// two seats of one name. Null draws the seat's own name, which for a
  /// computer seat is its character's name ([seatShownName]).
  final String? displayName;

  /// C-682: the spoken words for how this seat came in (`seat.via`), or null
  /// for a seat that shows no origin mark. When set, the glyph is drawn on the
  /// token disc and the card reads as one node, name and origin together.
  final String? originLabel;

  @override
  Widget build(BuildContext context) {
    final Color seatColor = LudoColors.seats[seat.seat];
    final bool offline = seatCardShowsOffline(seat);
    final Color tileColor = offline
        ? LudoColors.inkMuted.withValues(alpha: 0.08)
        : seatColor.withValues(alpha: 0.16);

    final String? origin = originLabel;
    final TextStyle nameStyle = seatCardNameStyle(context, offline: offline);
    final String? flag = countryFlagEmoji(seat.country) == null
        ? null
        : seat.country;
    final Widget card = Container(
      key: Key('lobby-seat-${seat.seat}'),
      constraints: const BoxConstraints(minHeight: kSeatCardMinHeight),
      padding: const EdgeInsets.symmetric(
        horizontal: kSeatCardHorizontalPadding,
        vertical: kSpace2,
      ),
      decoration: BoxDecoration(
        color: tileColor,
        borderRadius: BorderRadius.circular(kRadiusControl),
        // Rule 1's second signal on my own seat: an outline in my own
        // colour on top of the tint, never colour alone (doctrine P9).
        border: isMine ? Border.all(color: seatColor, width: 2) : null,
      ),
      child: Row(
        children: [
          // C-264 part B: the crown rides the disc itself rather than
          // claiming its own slot in the row, so a host's own card never
          // has to pay the name's width for it (rule B3). The badge sits
          // in the token's own SizedBox footprint (Clip.none so it can
          // perch over the corner) and never changes the token's size or
          // the 24dp the row reserves for it.
          //
          // RETURN 1 (run 73): the crown used to paint the Icon directly on
          // the disc's own colour, which left it half swallowed by the
          // disc. Painted later in the Stack (it already was, but with
          // nothing behind it to read against red) it now sits on a small
          // paper-coloured backing disc of its own, offset off the token's
          // top-end corner with PositionedDirectional (so it mirrors in ar
          // rather than staying pinned to the physical right), far enough
          // out that most of the badge clears the token and none of it
          // reaches the name's own box.
          SizedBox(
            width: kSeatCardTokenSlotWidth,
            height: kSeatCardTokenSlotWidth,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                DecoratedBox(
                  key: Key('lobby-seat-${seat.seat}-token'),
                  decoration: BoxDecoration(
                    color: seatColor,
                    shape: BoxShape.circle,
                  ),
                  child: SizedBox(
                    width: kSeatCardTokenSlotWidth,
                    height: kSeatCardTokenSlotWidth,
                    child: Center(
                      child: SeatMark(
                        seat: seat.seat,
                        size: kSeatCardTokenSlotWidth * 0.5,
                      ),
                    ),
                  ),
                ),
                if (isHost)
                  PositionedDirectional(
                    top: -6,
                    end: -3,
                    child: Container(
                      key: Key('lobby-seat-${seat.seat}-host'),
                      width: kSpace3,
                      height: kSpace3,
                      alignment: Alignment.center,
                      decoration: const BoxDecoration(
                        color: LudoColors.paperElevated,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.emoji_events_outlined,
                        size: kSpace2,
                        color: seatColor,
                      ),
                    ),
                  ),
                if (origin != null)
                  PositionedDirectional(
                    bottom: -8,
                    end: -8,
                    child: SeatOriginMark(
                      key: Key('seat-origin-${seat.seat}'),
                      seat: seat.seat,
                      via: seatOriginOf(seat),
                      label: origin,
                    ),
                  ),
              ],
            ),
          ),
          SizedBox(
            width: origin != null
                ? kSeatCardTokenGap + kSeatCardMarkGap
                : kSeatCardTokenGap,
          ),
          // The name gets the row's own line to itself; the "You" tag
          // drops to a second, smaller line beneath it instead of
          // sharing the name's line with the crown and the offline icon
          // (rule B1: up to 8 characters shown in full, never squeezed).
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (flag != null) ...[
                      CountryFlag(
                        key: Key('lobby-seat-flag-${seat.seat}'),
                        code: flag,
                        fontSize: nameStyle.fontSize ?? 14,
                      ),
                      const SizedBox(width: kCountryFlagGap),
                    ],
                    Expanded(
                      child: Text(
                        displayName ?? _shownName(context),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: nameStyle,
                      ),
                    ),
                  ],
                ),
                if (isMine) ...[
                  const SizedBox(height: kSpaceTight),
                  DecoratedBox(
                    key: Key('lobby-seat-${seat.seat}-you'),
                    decoration: BoxDecoration(
                      color: seatColor,
                      borderRadius: BorderRadius.circular(kRadiusControl),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: kSpace2,
                        vertical: kSpaceTight,
                      ),
                      child: Text(
                        youLabel,
                        style:
                            Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: LudoColors.actionOn,
                              fontWeight: FontWeight.w700,
                            ) ??
                            const TextStyle(
                              color: LudoColors.actionOn,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          // Rule 1's last line: a disconnected seat carries its own icon,
          // not only the muted tile and text (doctrine P9).
          if (offline) ...[
            const SizedBox(width: kSeatCardOfflineIconGap),
            const Icon(
              Icons.wifi_off,
              size: kSeatCardOfflineIconWidth,
              color: LudoColors.inkMuted,
            ),
          ],
        ],
      ),
    );
    return origin == null ? card : MergeSemantics(child: card);
  }

  /// The seat's own name when no [displayName] was handed in. Only a
  /// computer seat needs the app's language for it.
  String _shownName(BuildContext context) {
    if (seat.bot == null) {
      return seat.name;
    }
    return seatShownName(AppLocalizations.of(context), seat);
  }
}

/// C-254 rule 2: a seat nobody has taken yet. Thin outline, neutral
/// colour, an empty disc outline, the shared "waiting for a friend"
/// string. Never tappable: no gesture handler anywhere in this tree.
class OpenSeatCard extends StatelessWidget {
  const OpenSeatCard({super.key, required this.index, required this.label});

  final int index;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: Key('lobby-seat-open-$index'),
      constraints: const BoxConstraints(minHeight: kSeatCardMinHeight),
      padding: const EdgeInsets.symmetric(
        horizontal: kSpace3,
        vertical: kSpace2,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(kRadiusControl),
        border: Border.all(
          color: LudoColors.inkMuted.withValues(alpha: 0.45),
          width: 1,
        ),
      ),
      child: Row(
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: LudoColors.inkMuted.withValues(alpha: 0.6),
                width: 1.4,
              ),
            ),
            child: const SizedBox(width: kSpace6, height: kSpace6),
          ),
          const SizedBox(width: kSpace2),
          Expanded(
            // An app string, not a player name: it wraps to as many lines as
            // the half-width card needs at the ambient text scale and is never
            // cut. The card (minHeight only) and the two-up row's
            // IntrinsicHeight grow to it.
            child: Text(
              label,
              style: const TextStyle(color: LudoColors.inkMuted),
            ),
          ),
        ],
      ),
    );
  }
}
