// In-room voice, the microphone button and its line (DESIGN-X250 section 2
// rules 1 and 2, order 767). Off: a crossed microphone and the permanent
// "You are muted" line. On: the button fills with the seat colour and a ring
// around it moves with the input level (sight, not only sound). Reduced
// motion: the ring is drawn and stays still.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../l10n/gen/app_localizations.dart';
import 'refused_shake.dart';
import 'theme.dart';
import 'voice_consent.dart' show kVoiceTarget;
import 'voice_session.dart';

/// How far the level ring reaches past the button at full input.
const double kVoiceRingReach = 6;

/// How long the ring takes to follow a level change. Well under 900 ms.
const Duration kVoiceRingEase = Duration(milliseconds: 120);

/// The microphone button. Keyed `voice-mic-button`; its icon is keyed
/// `voice-mic-on` or `voice-mic-off`, the ring `voice-mic-ring`.
class VoiceMicButton extends StatefulWidget {
  const VoiceMicButton({
    super.key,
    required this.seat,
    required this.on,
    required this.level,
    required this.refusals,
    required this.onPressed,
  });

  final int seat;
  final bool on;
  final ValueListenable<double> level;

  /// Moves once per refused tap; each move shakes the button once.
  final int refusals;
  final VoidCallback onPressed;

  @override
  State<VoiceMicButton> createState() => _VoiceMicButtonState();
}

class _VoiceMicButtonState extends State<VoiceMicButton> {
  final RefusedMotionTrigger _shake = RefusedMotionTrigger();

  @override
  void didUpdateWidget(VoiceMicButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.refusals != oldWidget.refusals) {
      _shake.fire();
    }
  }

  @override
  void dispose() {
    _shake.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final bool still = MediaQuery.disableAnimationsOf(context);
    final Color seatColor = LudoColors.seats[widget.seat.clamp(0, 3)];
    final bool on = widget.on;
    final String label = on ? loc.voiceMicOff : loc.voiceMicButton;
    final Widget face = DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: on ? seatColor : LudoColors.paper,
        border: Border.all(
          color: on ? LudoColors.ink : LudoColors.inkMuted,
          width: 2,
        ),
      ),
      child: SizedBox(
        width: 36,
        height: 36,
        child: Icon(
          on ? Icons.mic_rounded : Icons.mic_off_rounded,
          key: Key(on ? 'voice-mic-on' : 'voice-mic-off'),
          size: 20,
          // White on a seat colour reads on all four; ink on paper.
          color: on ? Colors.white : LudoColors.ink,
        ),
      ),
    );
    final Widget ring = !on
        ? const SizedBox.shrink()
        : still
        ? const _LevelRing(level: 0.5, color: LudoColors.ink)
        : ValueListenableBuilder<double>(
            valueListenable: widget.level,
            builder: (BuildContext context, double level, Widget? _) =>
                TweenAnimationBuilder<double>(
                  tween: Tween<double>(end: level.clamp(0, 1)),
                  duration: kVoiceRingEase,
                  builder: (BuildContext context, double v, Widget? _) =>
                      _LevelRing(level: v, color: LudoColors.ink),
                ),
          );
    return RefusedMotion(
      trigger: _shake,
      child: Semantics(
        key: const Key('voice-mic-button'),
        button: true,
        toggled: on,
        label: label,
        excludeSemantics: true,
        child: Tooltip(
          message: label,
          excludeFromSemantics: true,
          child: Material(
            type: MaterialType.transparency,
            child: InkResponse(
              onTap: widget.onPressed,
              radius: kVoiceTarget / 2,
              child: SizedBox(
                width: kVoiceTarget,
                height: kVoiceTarget,
                child: Stack(
                  alignment: Alignment.center,
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    Positioned.fill(
                      child: KeyedSubtree(
                        key: const Key('voice-mic-ring'),
                        child: ring,
                      ),
                    ),
                    face,
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A ring just outside the 36 dp face: at rest it hugs it, at full input it
/// reaches [kVoiceRingReach] further and thickens.
class _LevelRing extends StatelessWidget {
  const _LevelRing({required this.level, required this.color});

  final double level;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: CustomPaint(
        painter: _RingPainter(level: level, color: color),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter({required this.level, required this.color});

  final double level;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final double r = 18 + 2 + level * kVoiceRingReach;
    canvas.drawCircle(
      size.center(Offset.zero),
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5 + level * 2
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.level != level || old.color != color;
}

/// The line beside the microphone. Keyed `voice-mic-line`, with the line's
/// own id in `voice-mic-line-<id>`. A polite live region, so TalkBack reads
/// a refusal when it appears.
class VoiceMicLineView extends StatelessWidget {
  const VoiceMicLineView({super.key, required this.line});

  final VoiceMicLine line;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final (String text, IconData icon) = switch (line) {
      VoiceMicLine.muted => (loc.voiceMutedLine, Icons.mic_off_rounded),
      VoiceMicLine.beforePrompt => (
        loc.voicePromptLine,
        Icons.mic_none_rounded,
      ),
      VoiceMicLine.denied => (loc.voiceMicDenied, Icons.block_rounded),
      VoiceMicLine.deniedForever => (
        loc.voiceMicBlocked,
        Icons.settings_rounded,
      ),
      VoiceMicLine.failed => (loc.voiceMicFailed, Icons.error_outline_rounded),
      VoiceMicLine.lost => (loc.voiceMicLost, Icons.wifi_off_rounded),
      VoiceMicLine.taken => (loc.voiceMicTaken, Icons.phone_in_talk_rounded),
      VoiceMicLine.nobodyYet => (
        loc.voiceNobodyYet,
        Icons.hourglass_empty_rounded,
      ),
    };
    final TextStyle? style = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: LudoColors.ink);
    return Semantics(
      key: const Key('voice-mic-line'),
      liveRegion: true,
      container: true,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(
          kSpace2,
          0,
          kSpace2,
          kSpace1,
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: <Widget>[
            Icon(icon, size: 16, color: LudoColors.ink),
            const SizedBox(width: kSpace1),
            Flexible(
              child: Text(
                text,
                key: Key('voice-mic-line-${line.name}'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: style,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
