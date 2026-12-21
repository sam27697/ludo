// In-room voice, the microphone button and its line (DESIGN-X250 section 2
// rules 1 and 2, order 767). The button is a round candy button in the
// home redesign's family (home_style.dart). Off: a paper face and a crossed
// microphone. On: an aqua face and the microphone, with aqua waves and
// specks around it that follow the input level (sight, not only sound).
// Reduced motion: one ring is drawn and stays still.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../l10n/gen/app_localizations.dart';
import 'home_brand.dart';
import 'home_style.dart';
import 'refused_shake.dart';
import 'theme.dart';
import 'voice_consent.dart' show kVoiceTarget;
import 'voice_session.dart';

/// How far the waves reach past the button at full input.
const double kVoiceRingReach = 14;

/// How long the waves take to follow a level change. Well under 900 ms.
const Duration kVoiceRingEase = Duration(milliseconds: 120);

/// How long one wave takes to travel out from the button.
const Duration kVoiceWavePeriod = Duration(milliseconds: 1400);

/// The microphone button. Keyed `voice-mic-button`; its icon is keyed
/// `voice-mic-on` or `voice-mic-off`, the waves `voice-mic-ring`.
class VoiceMicButton extends StatefulWidget {
  const VoiceMicButton({
    super.key,
    required this.seat,
    required this.on,
    required this.level,
    required this.refusals,
    required this.onPressed,
    this.onLongPress,
    this.diameter = kVoiceTarget,
  });

  final int seat;
  final bool on;
  final ValueListenable<double> level;

  /// Moves once per refused tap; each move shakes the button once.
  final int refusals;
  final VoidCallback onPressed;

  /// Opens who can hear this phone. Null: no long press.
  final VoidCallback? onLongPress;

  /// The button's face and its hit box, never under [kVoiceTarget].
  final double diameter;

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
    final bool on = widget.on;
    final double d = math.max(kVoiceTarget, widget.diameter);
    final String label = on ? loc.voiceMicOff : loc.voiceMicButton;
    final Widget face = CustomPaint(
      painter: HomeGoldFramePainter(
        radius: d / 2,
        strong: false,
        tone: on ? HomeTone.secondary : HomeTone.quiet,
      ),
      child: SizedBox(
        width: d,
        height: d,
        child: Padding(
          // The icon sits on the face, above the lip.
          padding: const EdgeInsets.only(bottom: kHomeButtonLip),
          child: Center(
            child: Icon(
              on ? Icons.mic_rounded : Icons.mic_off_rounded,
              key: Key(on ? 'voice-mic-on' : 'voice-mic-off'),
              size: d * 0.42,
              // Night on aqua and ink on paper both read well past 4.5:1.
              color: on ? HomeColors.night : LudoColors.ink,
            ),
          ),
        ),
      ),
    );
    final Widget waves = !on
        ? const SizedBox.shrink()
        : still
        ? _MicWaves(level: 0.5, phase: 0, still: true, radius: d / 2)
        : ValueListenableBuilder<double>(
            valueListenable: widget.level,
            builder: (BuildContext context, double level, Widget? _) =>
                TweenAnimationBuilder<double>(
                  tween: Tween<double>(end: level.clamp(0, 1)),
                  duration: kVoiceRingEase,
                  builder: (BuildContext context, double v, Widget? _) =>
                      _WavesClock(level: v, radius: d / 2),
                ),
          );
    return RefusedMotion(
      trigger: _shake,
      child: Semantics(
        key: const Key('voice-mic-button'),
        button: true,
        toggled: on,
        label: label,
        onLongPress: widget.onLongPress,
        onLongPressHint: widget.onLongPress == null ? null : loc.voiceRowsTitle,
        excludeSemantics: true,
        child: Tooltip(
          message: label,
          excludeFromSemantics: true,
          child: HomePressSink(
            enabled: true,
            child: Material(
              type: MaterialType.transparency,
              child: InkResponse(
                onTap: widget.onPressed,
                onLongPress: widget.onLongPress,
                radius: d / 2,
                child: SizedBox(
                  width: d,
                  height: d,
                  child: Stack(
                    alignment: Alignment.center,
                    clipBehavior: Clip.none,
                    children: <Widget>[
                      Positioned.fill(
                        child: KeyedSubtree(
                          key: const Key('voice-mic-ring'),
                          child: waves,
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
      ),
    );
  }
}

/// Runs the waves' travel while the microphone is on, at [level].
class _WavesClock extends StatefulWidget {
  const _WavesClock({required this.level, required this.radius});

  final double level;
  final double radius;

  @override
  State<_WavesClock> createState() => _WavesClockState();
}

class _WavesClockState extends State<_WavesClock>
    with SingleTickerProviderStateMixin {
  late final AnimationController _clock = AnimationController(
    vsync: this,
    duration: kVoiceWavePeriod,
  )..repeat();

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _clock,
      builder: (BuildContext context, Widget? _) => _MicWaves(
        level: widget.level,
        phase: _clock.value,
        still: false,
        radius: widget.radius,
      ),
    );
  }
}

/// Three aqua rings leaving the button and a few specks riding out with
/// them; louder input sends them further and brighter. [still] draws one
/// fixed ring instead.
class _MicWaves extends StatelessWidget {
  const _MicWaves({
    required this.level,
    required this.phase,
    required this.still,
    required this.radius,
  });

  final double level;
  final double phase;
  final bool still;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: CustomPaint(
        painter: _WavesPainter(
          level: level,
          phase: phase,
          still: still,
          radius: radius,
        ),
      ),
    );
  }
}

class _WavesPainter extends CustomPainter {
  const _WavesPainter({
    required this.level,
    required this.phase,
    required this.still,
    required this.radius,
  });

  final double level;
  final double phase;
  final bool still;
  final double radius;

  static const int _waves = 3;
  static const int _specks = 8;

  @override
  void paint(Canvas canvas, Size size) {
    final Offset c = size.center(Offset.zero);
    if (still) {
      canvas.drawCircle(
        c,
        radius + 4,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = HomeColors.aquaLip,
      );
      return;
    }
    final double l = level.clamp(0.0, 1.0);
    final double reach = kVoiceRingReach * (0.3 + 0.7 * l);
    for (int i = 0; i < _waves; i++) {
      final double t = (phase + i / _waves) % 1;
      final double alpha = (1 - t) * (0.2 + 0.7 * l);
      canvas.drawCircle(
        c,
        radius + 2 + t * reach,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5 + 1.5 * l * (1 - t)
          ..color = HomeColors.aquaBottom.withValues(alpha: alpha),
      );
    }
    if (l < 0.08) {
      return;
    }
    for (int i = 0; i < _specks; i++) {
      final double t = (phase * 1.3 + i * 0.37) % 1;
      final double a = 2 * math.pi * (i / _specks) + phase * 0.6;
      final double r = radius + 3 + t * reach * 1.15;
      canvas.drawCircle(
        c + Offset(math.cos(a), math.sin(a)) * r,
        1.2 + 1.3 * l,
        Paint()..color = HomeColors.aquaTop.withValues(alpha: (1 - t) * l),
      );
    }
  }

  @override
  bool shouldRepaint(_WavesPainter old) =>
      old.level != level ||
      old.phase != phase ||
      old.still != still ||
      old.radius != radius;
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
