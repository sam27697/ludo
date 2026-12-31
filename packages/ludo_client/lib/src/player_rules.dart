// The rules a player accepts once before a typed name or message leaves the
// phone (docs/PROTOCOL.md section 59). The name dialog and the typed part of
// the chat sheet both show [PlayerRulesNote] inside themselves; neither opens
// a window of its own for it.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/gen/app_localizations.dart';
import 'feedback.dart';
import 'home_brand.dart';
import 'photo_controls.dart' show PhotoStatusLine;
import 'player_sheet.dart' show openOutside;
import 'server_config.dart';
import 'theme.dart';

/// SharedPreferences bool: the rules for names and typed messages were
/// accepted on this phone.
const String kPlayerRulesKey = 'player_rules_agreed';

/// Set only when the answer could not be written: it then holds until the app
/// closes.
bool _heldForRun = false;

/// True when the rules were accepted. A read that fails counts as not
/// accepted.
Future<bool> playerRulesAgreed() async {
  if (_heldForRun) {
    return true;
  }
  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    return prefs.getBool(kPlayerRulesKey) ?? false;
  } on Object catch (error, stack) {
    _report(error, stack, 'reading the player rules answer');
    return false;
  }
}

/// Keeps the acceptance. A write that fails does not stop the player.
Future<void> agreePlayerRules() async {
  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    if (!await prefs.setBool(kPlayerRulesKey, true)) {
      throw StateError('the store refused the player rules answer');
    }
  } on Object catch (error, stack) {
    _heldForRun = true;
    _report(error, stack, 'storing the player rules answer');
  }
}

/// Forgets the answer held in memory.
@visibleForTesting
void debugResetPlayerRules() {
  _heldForRun = false;
}

void _report(Object error, StackTrace stack, String doing) {
  FlutterError.reportError(
    FlutterErrorDetails(
      exception: error,
      stack: stack,
      library: 'player rules',
      context: ErrorDescription(doing),
    ),
  );
}

/// The rules line, the link to the rules page and, when the page did not open,
/// the line that says so.
class PlayerRulesNote extends StatefulWidget {
  const PlayerRulesNote({
    super.key,
    this.origin,
    this.openUrl,
    this.feedback,
    this.action,
    this.textColor = HomeColors.night,
    this.linkColor = HomeColors.violet,
  });

  /// The server whose rules page is linked; [accountOrigin] when null.
  final Uri? origin;
  final Future<bool> Function(Uri url)? openUrl;
  final FeedbackService? feedback;

  /// A control that shares the link's row and wraps under it when it must.
  final Widget? action;

  /// The colours of the surface the note sits on.
  final Color textColor;
  final Color linkColor;

  @override
  State<PlayerRulesNote> createState() => _PlayerRulesNoteState();
}

class _PlayerRulesNoteState extends State<PlayerRulesNote> {
  bool _openFailed = false;

  Future<void> _read() async {
    final FeedbackService feedback =
        widget.feedback ?? FeedbackScope.of(context);
    feedback.play(FeedbackCue.tap);
    setState(() => _openFailed = false);
    final String language = Localizations.localeOf(context).languageCode == 'ar'
        ? 'ar'
        : 'en';
    final bool opened = await openOutside(
      (widget.origin ?? accountOrigin()).replace(
        path: '/rules',
        query: 'lang=$language',
      ),
      widget.openUrl,
    );
    if (!opened && mounted) {
      feedback.play(FeedbackCue.invalidTap);
      setState(() => _openFailed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final TextTheme textTheme = Theme.of(context).textTheme;
    final Widget? action = widget.action;
    return Column(
      key: const Key('player-rules-note'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          loc.playerRulesLine,
          textAlign: TextAlign.center,
          style: textTheme.bodyMedium?.copyWith(
            color: widget.textColor,
            height: 1.4,
          ),
        ),
        const SizedBox(height: kSpace1),
        Wrap(
          alignment: action == null
              ? WrapAlignment.center
              : WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: kSpace2,
          runSpacing: kSpace1,
          children: <Widget>[
            TextButton.icon(
              key: const Key('player-rules-read'),
              onPressed: _read,
              style: TextButton.styleFrom(
                foregroundColor: widget.linkColor,
                minimumSize: const Size(48, 48),
              ),
              icon: const Icon(Icons.open_in_new_rounded, size: 20),
              label: Text(loc.photoRulesRead, textAlign: TextAlign.center),
            ),
            ?action,
          ],
        ),
        if (_openFailed) ...<Widget>[
          const SizedBox(height: kSpace1),
          PhotoStatusLine(
            key: const Key('player-rules-line'),
            text: loc.photoRulesOpenFailed,
            refusal: true,
          ),
        ],
      ],
    );
  }
}
