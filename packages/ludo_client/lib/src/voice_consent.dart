// In-room voice, the consent half (DESIGN-X250 section 2 rules 3 and 4,
// order 766). No audio and no microphone exist yet: these are the per-player
// mute on a seat, the listener's ask sheet, the speaker's rows and the voice
// report rows. Every state drawn here comes from the server's `voice_state`
// and `voice_ask` (docs/PROTOCOL.md section 46).

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../l10n/gen/app_localizations.dart';
import 'net/voice_state.dart';
import 'theme.dart';

/// The microphone button ships on since the release that turned voice on
/// (2026-12-14). The server still decides per room: with `VOICE_ENABLED`
/// off, or a build below `kVoiceMinBuild`, `voice_state` lists the seat as
/// unavailable and no button shows. A test sets
/// `GameScreen.voiceClientEnabled` itself, never by editing this constant.
const bool kVoiceClientEnabled = true;

/// Every voice control is at least this tall and wide (doctrine P9).
const double kVoiceTarget = 48;

/// How long the ask sheet takes to come up. Reduced motion: no slide.
const Duration kVoiceAskEntrance = Duration(milliseconds: 220);

/// What the one voice icon on another player's seat says and does.
enum VoiceSeatMode {
  /// Not muted, and no "Not now" stands: a speaker. A tap mutes them.
  listening,

  /// Muted on this phone: a crossed speaker. A tap unmutes them. Outranks
  /// [declined]: unmuting goes back to it.
  muted,

  /// This phone said "Not now" to them: a crossed ear. A tap allows them,
  /// the way back from a "Not now" tapped by mistake.
  declined,

  /// They are asking to be heard and the ask sheet is up: an ear with a dot.
  /// A tap allows them, as the sheet's Allow does.
  asking,
}

/// The one voice icon on another player's seat: whether this phone hears
/// them, and the one tap that changes it (DESIGN-X250 section 2 rules 3 and
/// 4). Its state is a shape, never only a colour. Keyed `voice-mute-<seat>`
/// while a tap mutes or unmutes (its icon `voice-mute-<seat>-on` or
/// `-off`), `voice-allow-<seat>` while a tap allows. [pulse] moves once when
/// the player says "Not now", and the icon swells once (not under reduced
/// motion) so the way back is seen.
class VoiceSeatButton extends StatelessWidget {
  const VoiceSeatButton({
    super.key,
    required this.seat,
    required this.name,
    required this.mode,
    required this.onPressed,
    this.pulse = 0,
  });

  final int seat;
  final String name;
  final VoiceSeatMode mode;
  final VoidCallback onPressed;
  final int pulse;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final Widget button = switch (mode) {
      VoiceSeatMode.listening || VoiceSeatMode.muted => _SeatRoundButton(
        key: Key('voice-mute-$seat'),
        label: mode == VoiceSeatMode.muted
            ? loc.voiceUnmuteSeat(name)
            : loc.voiceMuteSeat(name),
        toggled: mode == VoiceSeatMode.muted,
        icon: mode == VoiceSeatMode.muted
            ? Icons.volume_off_rounded
            : Icons.volume_up_rounded,
        iconKey: Key(
          mode == VoiceSeatMode.muted
              ? 'voice-mute-$seat-on'
              : 'voice-mute-$seat-off',
        ),
        seat: seat,
        onPressed: onPressed,
      ),
      VoiceSeatMode.declined || VoiceSeatMode.asking => _SeatRoundButton(
        key: Key('voice-allow-$seat'),
        label: loc.voiceAllowName(name),
        icon: mode == VoiceSeatMode.declined
            ? Icons.hearing_disabled_rounded
            : Icons.hearing_rounded,
        badge: mode == VoiceSeatMode.asking,
        seat: seat,
        onPressed: onPressed,
      ),
    };
    if (pulse == 0 || MediaQuery.disableAnimationsOf(context)) {
      return button;
    }
    return TweenAnimationBuilder<double>(
      key: ValueKey<int>(pulse),
      tween: Tween<double>(begin: 0, end: 1),
      duration: kVoiceSeatPulse,
      builder: (BuildContext context, double t, Widget? child) =>
          Transform.scale(scale: 1 + 0.3 * math.sin(math.pi * t), child: child),
      child: button,
    );
  }
}

/// The one swell after "Not now". Well under 900 ms.
const Duration kVoiceSeatPulse = Duration(milliseconds: 600);

/// A paper disc with a seat-coloured rim and an ink icon, on a 48 dp target
/// whatever the board's cell size.
class _SeatRoundButton extends StatelessWidget {
  const _SeatRoundButton({
    super.key,
    required this.label,
    required this.icon,
    required this.seat,
    required this.onPressed,
    this.toggled,
    this.iconKey,
    this.badge = false,
  });

  final String label;
  final IconData icon;
  final int seat;
  final VoidCallback onPressed;
  final bool? toggled;
  final Key? iconKey;

  /// A small dot in the seat's colour on the disc: someone is asking.
  final bool badge;

  @override
  Widget build(BuildContext context) {
    final Color rim = LudoColors.seats[seat.clamp(0, 3)];
    return Semantics(
      button: true,
      toggled: toggled,
      label: label,
      excludeSemantics: true,
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: Material(
          type: MaterialType.transparency,
          child: InkResponse(
            onTap: onPressed,
            radius: kVoiceTarget / 2,
            child: SizedBox(
              width: kVoiceTarget,
              height: kVoiceTarget,
              child: Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: LudoColors.paper,
                    shape: BoxShape.circle,
                    border: Border.all(color: rim, width: 2),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: <Widget>[
                        Icon(
                          icon,
                          key: iconKey,
                          size: 18,
                          color: LudoColors.ink,
                        ),
                        if (badge)
                          PositionedDirectional(
                            top: -4,
                            end: -4,
                            child: Container(
                              key: const Key('voice-seat-asking-dot'),
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                color: rim,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: LudoColors.paper,
                                  width: 1.5,
                                ),
                              ),
                            ),
                          ),
                      ],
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
}

/// The listener's sheet over the board: one line naming the speaker, two
/// big buttons and the mute shortcut. One tap each, no confirm step. It is
/// not a modal: the board above it keeps working. Keyed `voice-ask-sheet`.
class VoiceAskSheet extends StatelessWidget {
  const VoiceAskSheet({
    super.key,
    required this.seat,
    required this.name,
    required this.onAllow,
    required this.onNotNow,
    required this.onMute,
  });

  final int seat;
  final String name;
  final VoidCallback onAllow;
  final VoidCallback onNotNow;
  final VoidCallback onMute;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final TextTheme textTheme = Theme.of(context).textTheme;
    final bool still = MediaQuery.disableAnimationsOf(context);
    final Color rim = LudoColors.seats[seat.clamp(0, 3)];
    final Widget card = Material(
      key: const Key('voice-ask-sheet'),
      color: LudoColors.paper,
      elevation: 6,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(kRadiusControl * 2),
        ),
        side: BorderSide(color: rim, width: 2),
      ),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(
          kSpace4,
          kSpace4,
          kSpace4,
          kSpace3,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Semantics(
              liveRegion: true,
              child: Text(
                loc.voiceAskLine(name),
                key: const Key('voice-ask-line'),
                style: textTheme.titleMedium?.copyWith(color: LudoColors.ink),
              ),
            ),
            const SizedBox(height: kSpace3),
            Row(
              children: <Widget>[
                Expanded(
                  child: FilledButton(
                    key: const Key('voice-ask-allow'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(kVoiceTarget, 56),
                      backgroundColor: LudoColors.action,
                    ),
                    onPressed: onAllow,
                    child: Text(loc.voiceAllow),
                  ),
                ),
                const SizedBox(width: kSpace3),
                Expanded(
                  child: OutlinedButton(
                    key: const Key('voice-ask-not-now'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(kVoiceTarget, 56),
                      foregroundColor: LudoColors.ink,
                    ),
                    onPressed: onNotNow,
                    child: Text(loc.voiceNotNow),
                  ),
                ),
              ],
            ),
            const SizedBox(height: kSpace1),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                key: const Key('voice-ask-mute'),
                style: TextButton.styleFrom(
                  minimumSize: const Size(kVoiceTarget, kVoiceTarget),
                  foregroundColor: LudoColors.ink,
                ),
                onPressed: onMute,
                icon: const Icon(Icons.volume_off_rounded),
                label: Text(loc.voiceMuteSeat(name)),
              ),
            ),
          ],
        ),
      ),
    );
    if (still) {
      return card;
    }
    return TweenAnimationBuilder<double>(
      key: ValueKey<int>(seat),
      tween: Tween<double>(begin: 1, end: 0),
      duration: kVoiceAskEntrance,
      curve: Curves.easeOutCubic,
      child: card,
      builder: (BuildContext context, double t, Widget? child) =>
          FractionalTranslation(translation: Offset(0, t), child: child),
    );
  }
}

/// One listener in the speaker's rows.
class VoiceListener {
  const VoiceListener({required this.seat, required this.name});

  final int seat;
  final String name;
}

/// The speaker's rows: who has been asked and what each said. A mute reads
/// as waiting, by the server's own mapping. Keyed `voice-rows`, each row
/// `voice-row-<seat>` with its state mark `voice-row-<seat>-<state>`.
class VoiceSpeakerRows extends StatelessWidget {
  const VoiceSpeakerRows({
    super.key,
    required this.speaker,
    required this.listeners,
    required this.state,
  });

  final int speaker;
  final List<VoiceListener> listeners;
  final VoiceState state;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final TextTheme textTheme = Theme.of(context).textTheme;
    return Column(
      key: const Key('voice-rows'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          loc.voiceRowsTitle,
          style: textTheme.titleMedium?.copyWith(
            color: LudoColors.ink,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: kSpace2),
        Row(
          key: const Key('voice-muted-line'),
          children: <Widget>[
            const Icon(
              Icons.mic_off_rounded,
              size: 20,
              color: LudoColors.inkMuted,
            ),
            const SizedBox(width: kSpace2),
            Expanded(
              child: Text(
                loc.voiceMutedLine,
                style: textTheme.bodyMedium?.copyWith(
                  color: LudoColors.inkMuted,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: kSpace2),
        for (final VoiceListener listener in listeners)
          _row(
            loc,
            textTheme,
            listener,
            state.rowFor(speaker: speaker, listener: listener.seat),
          ),
      ],
    );
  }

  Widget _row(
    AppLocalizations loc,
    TextTheme textTheme,
    VoiceListener listener,
    VoiceListenerRow row,
  ) {
    final (String word, IconData icon, String id) = switch (row) {
      VoiceListenerRow.waiting => (
        loc.voiceRowWaiting,
        Icons.hourglass_empty_rounded,
        'waiting',
      ),
      VoiceListenerRow.accepted => (
        loc.voiceRowAccepted,
        Icons.check_circle_rounded,
        'accepted',
      ),
      VoiceListenerRow.declined => (
        loc.voiceRowDeclined,
        Icons.remove_circle_outline_rounded,
        'declined',
      ),
      VoiceListenerRow.unavailable => (
        loc.voiceRowUnavailable,
        Icons.block_rounded,
        'unavailable',
      ),
    };
    final Color seatColor = LudoColors.seats[listener.seat.clamp(0, 3)];
    return Semantics(
      key: Key('voice-row-${listener.seat}'),
      container: true,
      label: loc.voiceRowLabel(listener.name, word),
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: kVoiceTarget),
        child: Row(
          children: <Widget>[
            DecoratedBox(
              decoration: BoxDecoration(
                color: seatColor,
                shape: BoxShape.circle,
              ),
              child: const SizedBox(width: kSpace3, height: kSpace3),
            ),
            const SizedBox(width: kSpace3),
            Expanded(
              child: Text(
                listener.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.bodyLarge?.copyWith(color: LudoColors.ink),
              ),
            ),
            const SizedBox(width: kSpace2),
            Icon(
              icon,
              key: Key('voice-row-${listener.seat}-$id'),
              size: 20,
              color: LudoColors.ink,
            ),
            const SizedBox(width: kSpace1),
            Text(
              word,
              style: textTheme.bodyMedium?.copyWith(color: LudoColors.ink),
            ),
          ],
        ),
      ),
    );
  }
}

/// One "Report X's voice" button per other human, in the chat sheet's report
/// path. Shown only while the room has a `voice_state`. Keyed
/// `voice-report-<seat>`.
class VoiceReportRows extends StatefulWidget {
  const VoiceReportRows({
    super.key,
    required this.seats,
    required this.onReport,
    required this.reported,
  });

  final List<VoiceListener> seats;
  final void Function(int seat) onReport;

  /// Seats already reported from this screen; their button is spent.
  final Set<int> reported;

  @override
  State<VoiceReportRows> createState() => _VoiceReportRowsState();
}

class _VoiceReportRowsState extends State<VoiceReportRows> {
  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (final VoiceListener s in widget.seats) ...<Widget>[
          const SizedBox(height: kSpace1),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: Key('voice-report-${s.seat}'),
              style: TextButton.styleFrom(
                minimumSize: const Size(kVoiceTarget, kVoiceTarget),
                foregroundColor: LudoColors.error,
              ),
              onPressed: widget.reported.contains(s.seat)
                  ? null
                  : () {
                      widget.onReport(s.seat);
                      setState(() {});
                    },
              icon: Icon(
                widget.reported.contains(s.seat)
                    ? Icons.check_rounded
                    : Icons.flag_outlined,
              ),
              label: Text(
                widget.reported.contains(s.seat)
                    ? loc.voiceReported
                    : loc.voiceReport(s.name),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
