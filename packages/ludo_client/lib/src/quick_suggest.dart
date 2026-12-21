// X305, docs/PROTOCOL.md section 50.8: a seated player suggests a quick
// message. The entry is the last chip of the quick messages sheet; this file
// is the small form it opens. Nothing typed here is logged or kept.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/gen/app_localizations.dart';
import 'feedback.dart';
import 'net/quick_catalog.dart';
import 'theme.dart';
import 'typed_chat.dart' show collapseChatText;

/// The field takes a little more than the limit, so an over-long paste is
/// seen as too long (red counter) instead of being cut silently.
const int _kSuggestFieldHardCap = kSuggestMaxCodePoints + 20;

/// Opens the form over [context]. [onSuggest] sends one line and says how it
/// ended; the form stays open to show the answer.
Future<void> showQuickSuggestDialog(
  BuildContext context, {
  required Future<SuggestOutcome> Function(String text) onSuggest,
  FeedbackService? feedback,
}) {
  return showDialog<void>(
    context: context,
    builder: (BuildContext dialogContext) =>
        QuickSuggestDialog(onSuggest: onSuggest, feedback: feedback),
  );
}

/// The time left before another suggestion, in whole minutes rounded up.
String quickSuggestWaitText(AppLocalizations loc, int retryMs) {
  final int minutes = (retryMs + 59999) ~/ 60000;
  final int safe = minutes < 1 ? 1 : minutes;
  if (safe < 60) {
    return loc.quickSuggestWaitMinutes(safe);
  }
  return loc.quickSuggestWaitHoursMinutes(safe ~/ 60, safe % 60);
}

/// The status line for [outcome], or null for none.
String? quickSuggestStatus(AppLocalizations loc, SuggestOutcome outcome) {
  return switch (outcome.kind) {
    SuggestKind.sent => loc.quickSuggestSent,
    SuggestKind.limit =>
      outcome.retryMs == null
          ? loc.quickSuggestLimitFull
          : loc.quickSuggestLimitWait(
              quickSuggestWaitText(loc, outcome.retryMs!),
            ),
    SuggestKind.refused => loc.quickSuggestRefused,
    SuggestKind.unavailable => loc.quickSuggestUnavailable,
    SuggestKind.muted => loc.quickSuggestMuted,
    SuggestKind.invalid => loc.typedChatBad(kSuggestMaxCodePoints),
    SuggestKind.failed => loc.typedChatNotSent,
  };
}

class QuickSuggestDialog extends StatefulWidget {
  const QuickSuggestDialog({super.key, required this.onSuggest, this.feedback});

  final Future<SuggestOutcome> Function(String text) onSuggest;
  final FeedbackService? feedback;

  @override
  State<QuickSuggestDialog> createState() => _QuickSuggestDialogState();
}

class _QuickSuggestDialogState extends State<QuickSuggestDialog> {
  final TextEditingController _field = TextEditingController();
  bool _sending = false;
  SuggestOutcome? _outcome;

  @override
  void initState() {
    super.initState();
    _field.addListener(_onDraft);
  }

  @override
  void dispose() {
    _field.removeListener(_onDraft);
    _field.dispose();
    super.dispose();
  }

  void _onDraft() {
    if (!mounted) {
      return;
    }
    setState(() {
      // A new edit takes a refusal down; a success stays until Close.
      if (_outcome?.kind != SuggestKind.sent) {
        _outcome = null;
      }
    });
  }

  bool get _done => _outcome?.kind == SuggestKind.sent;

  Future<void> _send() async {
    if (_sending || _done || normalizeSuggestText(_field.text) == null) {
      return;
    }
    final FeedbackService feedback =
        widget.feedback ?? FeedbackScope.of(context);
    setState(() => _sending = true);
    final SuggestOutcome outcome = await widget.onSuggest(_field.text);
    if (!mounted) {
      return;
    }
    feedback.play(
      outcome.kind == SuggestKind.sent
          ? FeedbackCue.tap
          : FeedbackCue.invalidTap,
    );
    setState(() {
      _sending = false;
      _outcome = outcome;
    });
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final TextTheme textTheme = Theme.of(context).textTheme;
    final String draft = _field.text;
    final String? collapsed = collapseChatText(draft);
    final int count = collapsed == null
        ? draft.runes.length
        : collapsed.runes.length;
    final bool bad =
        draft.isNotEmpty &&
        (collapsed == null ||
            collapsed.isEmpty ||
            count > kSuggestMaxCodePoints);
    final bool canSend =
        !_sending && !_done && normalizeSuggestText(draft) != null;
    final SuggestOutcome? outcome = _outcome;
    final String? status = outcome == null
        ? null
        : quickSuggestStatus(loc, outcome);
    final TextStyle? counterStyle = textTheme.bodySmall?.copyWith(
      color: bad ? LudoColors.error : LudoColors.inkMuted,
      fontWeight: bad ? FontWeight.w700 : FontWeight.w400,
      height: 1.5,
    );
    return AlertDialog(
      key: const Key('quick-suggest-dialog'),
      backgroundColor: LudoColors.paper,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(kRadiusControl * 2),
      ),
      title: Semantics(
        header: true,
        child: Text(
          loc.quickSuggestTitle,
          style: textTheme.titleLarge?.copyWith(
            color: LudoColors.ink,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              loc.quickSuggestIntro,
              style: textTheme.bodyMedium?.copyWith(
                color: LudoColors.inkMuted,
                height: 1.5,
              ),
            ),
            const SizedBox(height: kSpace3),
            TextField(
              key: const Key('quick-suggest-field'),
              controller: _field,
              enabled: !_done,
              autofocus: true,
              maxLines: 1,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _send(),
              inputFormatters: <TextInputFormatter>[
                LengthLimitingTextInputFormatter(_kSuggestFieldHardCap),
              ],
              style: textTheme.bodyLarge?.copyWith(color: LudoColors.ink),
              decoration: InputDecoration(
                hintText: loc.quickSuggestHint,
                filled: true,
                fillColor: LudoColors.paperElevated,
                contentPadding: const EdgeInsetsDirectional.symmetric(
                  horizontal: kSpace4,
                  vertical: kSpace3,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(kRadiusControl),
                  borderSide: BorderSide(
                    color: bad ? LudoColors.error : LudoColors.inkMuted,
                    width: 1.5,
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(kRadiusControl),
                  borderSide: BorderSide(
                    color: bad ? LudoColors.error : LudoColors.action,
                    width: 2,
                  ),
                ),
                disabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(kRadiusControl),
                  borderSide: BorderSide(
                    color: LudoColors.inkMuted.withValues(alpha: 0.4),
                  ),
                ),
              ),
            ),
            const SizedBox(height: kSpace1),
            Row(
              key: const Key('quick-suggest-counter'),
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[
                if (bad) ...<Widget>[
                  Flexible(
                    child: Text(
                      loc.typedChatBad(kSuggestMaxCodePoints),
                      style: counterStyle,
                    ),
                  ),
                  const SizedBox(width: kSpace2),
                ],
                Text(
                  loc.typedChatCounter(count, kSuggestMaxCodePoints),
                  style: counterStyle,
                ),
              ],
            ),
            if (status != null) ...<Widget>[
              const SizedBox(height: kSpace2),
              Semantics(
                liveRegion: true,
                child: Row(
                  key: Key('quick-suggest-status-${outcome!.kind.name}'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(
                        _done
                            ? Icons.check_circle_outline_rounded
                            : Icons.close_rounded,
                        size: 18,
                        color: _done ? LudoColors.action : LudoColors.error,
                      ),
                    ),
                    const SizedBox(width: kSpace2),
                    Expanded(
                      child: Text(
                        status,
                        style: textTheme.bodyMedium?.copyWith(
                          color: _done ? LudoColors.ink : LudoColors.error,
                          height: 1.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
      actionsAlignment: MainAxisAlignment.spaceBetween,
      actions: <Widget>[
        TextButton(
          key: const Key('quick-suggest-close'),
          onPressed: () => Navigator.of(context).pop(),
          style: TextButton.styleFrom(
            foregroundColor: LudoColors.ink,
            minimumSize: const Size(48, 48),
          ),
          child: Text(loc.quickSuggestClose),
        ),
        if (!_done)
          FilledButton(
            key: const Key('quick-suggest-send'),
            onPressed: canSend ? _send : null,
            style: FilledButton.styleFrom(
              backgroundColor: LudoColors.action,
              foregroundColor: LudoColors.actionOn,
              minimumSize: const Size(48, 48),
            ),
            child: Text(loc.quickSuggestSend),
          ),
      ],
    );
  }
}
