// Another player, up close (docs/PROTOCOL.md section 53): their photo large in
// the level frame, their name and level, and two quiet actions, report and
// hide on this phone. Opened from a league row or a friend row.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/gen/app_localizations.dart';
import 'feedback.dart';
import 'hidden_players.dart';
import 'home_brand.dart';
import 'home_style.dart';
import 'level_frame.dart';
import 'photo_avatar.dart';
import 'photo_controls.dart';
import 'theme.dart';
import 'typed_chat.dart' show buildReportUri;

/// Where the player was seen; the report says which.
enum PlayerPlace { league, friends }

/// Opens [url] outside the app through [openUrl], or the system when that is
/// null. False when nothing opened it, whether it said so or threw.
Future<bool> openOutside(
  Uri url,
  Future<bool> Function(Uri url)? openUrl,
) async {
  try {
    return openUrl != null
        ? await openUrl(url)
        : await launchUrl(url, mode: LaunchMode.externalApplication);
  } catch (error, stackTrace) {
    debugPrint('opening outside the app failed: $error\n$stackTrace');
    return false;
  }
}

/// Opens the sheet of the player [name]. [origin] is where [photo] lives.
Future<void> showPlayerSheet(
  BuildContext context, {
  required String name,
  required int level,
  required Uri origin,
  required PlayerPlace place,
  String? photo,
  Future<bool> Function(Uri url)? openUrl,
}) {
  return showHomeSheet<void>(
    context,
    builder: (BuildContext _) => _PlayerSheet(
      name: name,
      level: level,
      origin: origin,
      place: place,
      photo: photo,
      openUrl: openUrl,
    ),
  );
}

class _PlayerSheet extends StatefulWidget {
  const _PlayerSheet({
    required this.name,
    required this.level,
    required this.origin,
    required this.place,
    required this.photo,
    required this.openUrl,
  });

  final String name;
  final int level;
  final Uri origin;
  final PlayerPlace place;
  final String? photo;
  final Future<bool> Function(Uri url)? openUrl;

  @override
  State<_PlayerSheet> createState() => _PlayerSheetState();
}

class _PlayerSheetState extends State<_PlayerSheet> {
  /// As it was when the sheet opened; hiding or showing closes the sheet.
  late final bool _hidden = hiddenPlayers.isHidden(
    name: widget.name,
    photo: widget.photo,
  );

  bool _reportFailed = false;

  Future<void> _report() async {
    final FeedbackService feedback = FeedbackScope.of(context);
    feedback.play(FeedbackCue.tap);
    final AppLocalizations loc = AppLocalizations.of(context);
    setState(() => _reportFailed = false);
    final String body = loc.playerReportBody(
      widget.name,
      widget.photo ?? loc.playerReportNoPhoto,
      switch (widget.place) {
        PlayerPlace.league => loc.playerReportLeague,
        PlayerPlace.friends => loc.playerReportFriends,
      },
      DateTime.now().toUtc().toIso8601String(),
    );
    final bool opened = await openOutside(
      buildReportUri(body: body),
      widget.openUrl,
    );
    if (!opened && mounted) {
      feedback.play(FeedbackCue.invalidTap);
      setState(() => _reportFailed = true);
    }
  }

  void _toggleHidden() {
    FeedbackScope.of(context).play(FeedbackCue.tap);
    // Both change what the rows draw before their first wait, and report
    // their own failures.
    unawaited(
      _hidden
          ? hiddenPlayers.show(name: widget.name, photo: widget.photo)
          : hiddenPlayers.hide(name: widget.name, photo: widget.photo),
    );
    Navigator.of(context).pop();
  }

  Widget _action(Key key, IconData icon, String label, VoidCallback onPressed) {
    return HomeGoldFrame(
      child: TextButton.icon(
        key: key,
        onPressed: onPressed,
        style: homeGoldButtonStyle(minimumSize: const Size(48, 52)),
        icon: Icon(icon),
        label: Text(label, textAlign: TextAlign.center),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final TextTheme textTheme = Theme.of(context).textTheme;
    final String name = _hidden ? loc.hiddenPlayer : widget.name;
    return SingleChildScrollView(
      key: const Key('player-sheet'),
      padding: const EdgeInsets.fromLTRB(kSpace4, kSpace3, kSpace4, kSpace5),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Center(
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: LudoColors.inkMuted.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: kSpace4),
          Center(
            child: LevelAvatarFrame(
              level: widget.level,
              avatarSize: 96,
              excludeSemantics: true,
              child: PhotoAvatar(
                key: const Key('player-sheet-avatar'),
                name: name,
                size: 96,
                letterSize: 40,
                origin: widget.origin,
                photo: _hidden ? null : widget.photo,
              ),
            ),
          ),
          const SizedBox(height: kSpace3),
          Semantics(
            header: true,
            child: Text(
              name,
              key: const Key('player-sheet-name'),
              textAlign: TextAlign.center,
              style: textTheme.titleLarge?.copyWith(
                color: HomeColors.night,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Text(
            loc.profileLevel(widget.level),
            key: const Key('player-sheet-level'),
            textAlign: TextAlign.center,
            style: textTheme.bodyMedium?.copyWith(color: HomeColors.night),
          ),
          const SizedBox(height: kSpace4),
          if (_hidden)
            _action(
              const Key('player-sheet-show'),
              Icons.visibility_rounded,
              loc.playerShow,
              _toggleHidden,
            )
          else ...<Widget>[
            _action(
              const Key('player-sheet-hide'),
              Icons.visibility_off_rounded,
              loc.playerHide,
              _toggleHidden,
            ),
            const SizedBox(height: kSpace1),
            Text(
              loc.playerHideNote,
              key: const Key('player-sheet-hide-note'),
              textAlign: TextAlign.center,
              style: textTheme.bodySmall?.copyWith(color: HomeColors.night),
            ),
          ],
          const SizedBox(height: kSpace2),
          _action(
            const Key('player-sheet-report'),
            Icons.flag_rounded,
            loc.playerReport,
            _report,
          ),
          if (_reportFailed) ...<Widget>[
            const SizedBox(height: kSpace2),
            PhotoStatusLine(
              key: const Key('player-sheet-line'),
              text: loc.typedChatReportFailed,
              refusal: true,
            ),
          ],
        ],
      ),
    );
  }
}

/// Fades a row's new face in when the player is hidden or shown again. The
/// first build is drawn at once, and the old face is never drawn again.
class HiddenChangeFade extends StatefulWidget {
  const HiddenChangeFade({
    super.key,
    required this.hidden,
    required this.child,
  });

  final bool hidden;
  final Widget child;

  @override
  State<HiddenChangeFade> createState() => _HiddenChangeFadeState();
}

class _HiddenChangeFadeState extends State<HiddenChangeFade>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: kMotionShort,
    value: 1,
  );

  @override
  void didUpdateWidget(HiddenChangeFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.hidden != widget.hidden &&
        !MediaQuery.disableAnimationsOf(context)) {
      unawaited(_fade.forward(from: 0));
    }
  }

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _fade,
      alwaysIncludeSemantics: true,
      child: widget.child,
    );
  }
}
