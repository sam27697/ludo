// The table's corner controls: the quick message button standing over the
// microphone, at the bottom end of the screen in thumb reach. The end is the
// right in English and the left in Arabic, the mirror of the hint control at
// the bottom start.

import 'package:flutter/material.dart';

import 'theme.dart';

/// The microphone's face and hit box in the corner.
const double kCornerMicSize = 64;

/// The microphone at the least target size: while my own roll queue holds
/// the die row (it then stands under the tray's row), and on a band too low
/// or too narrow for the larger one.
const double kCornerMicSmall = 48;

/// The quick message button's face and hit box.
const double kCornerChatSize = 48;

/// The column's height with both controls: chat, the gap, the mic.
const double kCornerColumnHeight = kCornerChatSize + kSpace2 + kCornerMicSize;

/// How long a new line beside the mic stays up ("You are muted" and the
/// rest). After it the crossed or open mic and its label carry the state.
const Duration kMicLineLife = Duration(seconds: 3);

/// The controls at the bottom end of the height they are given. Either may
/// be absent. [stacked]: the chat button stands over the mic; otherwise it
/// stands beside the mic, on its start side, for a band too low for both.
class GameCornerColumn extends StatelessWidget {
  const GameCornerColumn({
    super.key,
    this.chat,
    this.mic,
    this.micSize = kCornerMicSize,
    this.stacked = true,
  });

  final Widget? chat;
  final Widget? mic;
  final double micSize;
  final bool stacked;

  @override
  Widget build(BuildContext context) {
    final Widget? chat = this.chat;
    final Widget? mic = this.mic;
    final List<Widget> children = <Widget>[
      if (chat != null)
        SizedBox.square(
          key: const Key('game-corner-chat'),
          dimension: kCornerChatSize,
          child: chat,
        ),
      if (chat != null && mic != null)
        SizedBox(width: stacked ? 0 : kSpace2, height: stacked ? kSpace2 : 0),
      if (mic != null)
        SizedBox.square(
          key: const Key('game-corner-mic'),
          dimension: micSize,
          child: mic,
        ),
    ];
    return Align(
      alignment: AlignmentDirectional.bottomEnd,
      widthFactor: 1,
      child: stacked
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: children,
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: children,
            ),
    );
  }
}
