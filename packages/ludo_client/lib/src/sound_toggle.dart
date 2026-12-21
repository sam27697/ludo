// Contract C-523 D7, reshaped by X301: the speaker button on home, lobby and
// game. A tap no longer flips everything at once; it opens a small sound
// menu with one switch per channel (Music, Sound effects, Vibration) and a
// last row that mutes everything, or turns everything back on when all is
// off. The icon shows the crossed speaker only while every channel is off
// ([FeedbackSettings.muted]).
//
// The menu is a small dialog pinned under the header at the reading end,
// not an overlay anchored to the button: a dialog is its own route, so the
// system back gesture closes the menu instead of leaving the screen, and
// TalkBack reads it as a separate window it cannot wander out of.

import 'package:flutter/material.dart';

import '../l10n/gen/app_localizations.dart';
import 'feedback.dart';
import 'theme.dart';

/// An icon button showing the speaker on while any channel is on and the
/// crossed speaker while all of them are off. A tap opens the sound menu.
/// [style] is the frame the settings button had on the screen that hosts
/// it, so each header keeps its own look.
///
/// Reading [FeedbackScope.settingsOf] registers this widget on the scope's
/// notifier, so the icon flips on the same frame the flag does, whoever
/// flipped it.
class SoundToggleButton extends StatelessWidget {
  const SoundToggleButton({super.key, this.style});

  final ButtonStyle? style;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final FeedbackSettings settings = FeedbackScope.settingsOf(context);
    final bool muted = settings.muted;

    void open() {
      // The settings and the service are read here, from the button's own
      // context: the menu's route sits under the app's navigator, which may
      // be above the scope that carries them.
      final FeedbackService service = FeedbackScope.of(context);
      showDialog<void>(
        context: context,
        barrierColor: Colors.black26,
        builder: (BuildContext context) =>
            SoundMenu(settings: settings, service: service),
      );
    }

    return Semantics(
      button: true,
      label: loc.soundToggleLabel,
      value: muted ? loc.soundMenuStateOff : loc.soundMenuStateOn,
      onTap: open,
      excludeSemantics: true,
      child: IconButton(
        onPressed: open,
        style: style,
        tooltip: loc.soundToggleLabel,
        icon: Icon(muted ? Icons.volume_off_rounded : Icons.volume_up_rounded),
      ),
    );
  }
}

/// Keys of the menu and its rows, for tests and probes.
const Key soundMenuKey = Key('sound-menu');
const Key soundMenuMusicKey = Key('sound-menu-music');
const Key soundMenuEffectsKey = Key('sound-menu-effects');
const Key soundMenuVibrationKey = Key('sound-menu-vibration');
const Key soundMenuMuteAllKey = Key('sound-menu-mute-all');

/// The sound menu: Music (unless the build has the music kill switch),
/// Sound effects, Vibration, and Mute all or Turn all on. Every switch acts
/// at once and the menu stays open; a tap outside it or the back gesture
/// closes it. Turning a channel on plays the light `tap` cue after the flip,
/// so the player feels the vibration they just turned on; turning one off
/// stays silent.
class SoundMenu extends StatelessWidget {
  const SoundMenu({super.key, required this.settings, required this.service});

  final FeedbackSettings settings;
  final FeedbackService service;

  /// One switch row, read by TalkBack as one stop: "Music, switch, on".
  /// The tile and its switch would otherwise be two separate nodes, the
  /// label on one and the state on the other.
  Widget _switchRow({
    required Key key,
    required IconData icon,
    required String label,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Semantics(
      key: key,
      container: true,
      toggled: value,
      enabled: true,
      label: label,
      onTap: () => onChanged(!value),
      excludeSemantics: true,
      child: SwitchListTile(
        secondary: Icon(icon),
        title: Text(label),
        value: value,
        onChanged: onChanged,
      ),
    );
  }

  void _change(bool turnsOn, void Function() apply) {
    apply();
    if (turnsOn) {
      service.play(FeedbackCue.tap);
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final ThemeData theme = Theme.of(context);
    return SafeArea(
      child: Align(
        alignment: AlignmentDirectional.topEnd,
        child: Padding(
          padding: const EdgeInsetsDirectional.only(
            top: kToolbarHeight,
            start: kSpace2,
            end: kSpace2,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 320),
            child: Material(
              key: soundMenuKey,
              type: MaterialType.card,
              elevation: 8,
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              child: ListenableBuilder(
                listenable: settings,
                builder: (BuildContext context, Widget? _) {
                  final bool muted = settings.muted;
                  return SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Semantics(
                          header: true,
                          child: Padding(
                            padding: const EdgeInsetsDirectional.fromSTEB(
                              kSpace4,
                              kSpace4,
                              kSpace4,
                              kSpace1,
                            ),
                            child: Text(
                              loc.soundToggleLabel,
                              style: theme.textTheme.titleSmall,
                            ),
                          ),
                        ),
                        if (settings.musicAvailable)
                          _switchRow(
                            key: soundMenuMusicKey,
                            icon: Icons.music_note_rounded,
                            label: loc.soundMenuMusic,
                            value: settings.music,
                            onChanged: (bool on) =>
                                _change(on, () => settings.music = on),
                          ),
                        _switchRow(
                          key: soundMenuEffectsKey,
                          icon: Icons.graphic_eq_rounded,
                          label: loc.soundMenuEffects,
                          value: settings.sound,
                          onChanged: (bool on) =>
                              _change(on, () => settings.sound = on),
                        ),
                        _switchRow(
                          key: soundMenuVibrationKey,
                          icon: Icons.vibration_rounded,
                          label: loc.soundMenuVibration,
                          value: settings.haptics,
                          onChanged: (bool on) =>
                              _change(on, () => settings.haptics = on),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          key: soundMenuMuteAllKey,
                          leading: Icon(
                            muted
                                ? Icons.volume_up_rounded
                                : Icons.volume_off_rounded,
                          ),
                          title: Text(
                            muted
                                ? loc.soundMenuUnmuteAll
                                : loc.soundMenuMuteAll,
                          ),
                          onTap: () =>
                              _change(muted, () => settings.muted = !muted),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
