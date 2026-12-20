// The table's small read-only log of the last three messages, quick or
// typed, at the top of the screen in the header band, for a while after each
// message (in front of the seat strip, which shows again after). Each line is the
// sender's seat mark (shape and colour, so colour is never the only signal),
// their name and what they said, one line each, newest at the bottom, older
// lines fainter. It takes no taps; TalkBack reads it as one node. The newest
// line is announced by the live bubble that shows it first (C-500), so the
// log itself is not a live region.

import 'package:flutter/material.dart';

import '../l10n/gen/app_localizations.dart';
import 'seat_mark.dart';
import 'theme.dart';

/// How long the log stays in the header band after its newest line. Then
/// the seat strip it stood in front of shows again.
const Duration kMessageLogLife = Duration(seconds: 12);

/// How many lines the log keeps.
const int kMessageLogLines = 3;

/// One row's height; three of them fill the 48 dp header band.
const double kMessageLogRow = 16;

/// One line of the log.
class MessageLogLine {
  const MessageLogLine({
    required this.seat,
    required this.name,
    required this.text,
    this.emoji,
  });

  final int seat;
  final String name;
  final String text;

  /// The quick message's emoji, drawn before the text; null for a typed
  /// line.
  final String? emoji;

  String get spoken => emoji == null ? text : '$emoji $text';
}

/// The log itself, oldest line first in [lines].
class MessageLog extends StatelessWidget {
  const MessageLog({super.key, required this.lines});

  final List<MessageLogLine> lines;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final List<MessageLogLine> shown = lines.length > kMessageLogLines
        ? lines.sublist(lines.length - kMessageLogLines)
        : lines;
    final String label = loc.messageLogLabel(
      shown
          .map((MessageLogLine l) => loc.chatSaid(l.name, l.spoken))
          .join('. '),
    );
    final TextStyle style =
        (Theme.of(context).textTheme.bodySmall ?? const TextStyle()).copyWith(
          fontSize: kTypeNote,
          height: 1.2,
          color: LudoColors.ink,
        );
    return Semantics(
      key: const Key('game-message-log'),
      container: true,
      label: label,
      excludeSemantics: true,
      child: IgnorePointer(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.end,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (int i = 0; i < shown.length; i++)
              Opacity(
                // Newest full, then fainter going up.
                opacity: switch (shown.length - 1 - i) {
                  0 => 1.0,
                  1 => 0.72,
                  _ => 0.5,
                },
                child: SizedBox(
                  key: Key('game-message-log-line-$i'),
                  height: kMessageLogRow,
                  child: Row(
                    children: <Widget>[
                      Container(
                        width: 12,
                        height: 12,
                        decoration: BoxDecoration(
                          color: LudoColors.seats[shown[i].seat.clamp(0, 3)],
                          shape: BoxShape.circle,
                        ),
                        child: Center(
                          child: SeatMark(seat: shown[i].seat, size: 6),
                        ),
                      ),
                      const SizedBox(width: kSpace1),
                      Flexible(
                        child: Text(
                          loc.chatSaid(shown[i].name, shown[i].spoken),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          softWrap: false,
                          textScaler: TextScaler.noScaling,
                          style: style,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
