// Quick messages: seventeen preset lines, sent as ids, never as text. The
// sheet that offers them lives here; the bubble that shows one in the header
// band is in chat_bubble.dart and GameScreen decides when it exists. Contract
// C-478 D3 to D5, docs/PROTOCOL.md section 25.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../l10n/gen/app_localizations.dart';
import 'chat_bubble.dart';
import 'feedback.dart' show FeedbackService;
import 'net/quick_catalog.dart';
import 'phrase_sounds.dart' show kPhraseSoundPools;
import 'quick_suggest.dart';
import 'theme.dart';
import 'typed_chat.dart';
import 'voice_consent.dart' show VoiceListener, VoiceReportRows;

export 'chat_bubble.dart' show kChatBubbleLife;

/// The ids the server knows, in the sheet's order. They are permanent.
const List<String> kQuickChatIds = <String>[
  'hi',
  'good_luck',
  'your_move',
  'nice',
  'lucky',
  'oops',
  'ha_ha',
  'revenge',
  'coming',
  'back_home',
  'no_way',
  'good_game',
  'race_me',
  'sparrow',
  'sakhnoo',
  'qalo',
  'whose_are_you',
];

/// One emoji per preset line, drawn before the line wherever the line is shown
/// as a preset. Decoration only, like the country flag: never in a semantics
/// label, never on a typed line.
const Map<String, String> kQuickChatEmoji = <String, String>{
  'hi': '\u{1F44B}',
  'good_luck': '\u{1F340}',
  'your_move': '\u{23F3}',
  'nice': '\u{1F44F}',
  'lucky': '\u{1F3B2}',
  'oops': '\u{1F62C}',
  'ha_ha': '\u{1F602}',
  'revenge': '\u{1F608}',
  'coming': '\u{1F3C3}',
  'back_home': '\u{1F3E0}',
  'no_way': '\u{1F631}',
  'good_game': '\u{1F91D}',
  'race_me': '\u{1F3C1}',
  'sparrow': '\u{1F426}',
  'sakhnoo': '\u{1F525}',
  'qalo': '\u{1F60F}',
  'whose_are_you': '\u{1F928}',
};

/// The emoji for [id], or null for an id not in [kQuickChatIds].
String? quickChatEmoji(String id) => kQuickChatEmoji[id];

/// How long this device's own button rests after a send that came back.
const Duration kQuickChatCooldown = Duration(milliseconds: 3000);

/// Section 25 rule 3's second bound: at most this many in [kQuickChatWindow].
const int kQuickChatPerWindow = 10;
const Duration kQuickChatWindow = Duration(milliseconds: 60000);

/// C-520 D1. The instant until which a send after [admitted] would be
/// refused by PROTOCOL.md section 25 rule 3, or null when a send at [now]
/// would be admitted. [admitted] is this seat's acknowledged sends,
/// oldest first, on the device clock.
DateTime? quickChatRestsUntil(List<DateTime> admitted, DateTime now) {
  if (admitted.isEmpty) {
    return null;
  }
  DateTime until = admitted.last.add(kQuickChatCooldown);
  if (admitted.length >= kQuickChatPerWindow) {
    final DateTime tenth = admitted[admitted.length - kQuickChatPerWindow];
    final DateTime windowEnd = tenth.add(kQuickChatWindow);
    if (windowEnd.isAfter(until)) {
      until = windowEnd;
    }
  }
  return until.isAfter(now) ? until : null;
}

/// The line for [id] in [loc]'s language, or null for an id not in
/// [kQuickChatIds].
String? quickChatLine(AppLocalizations loc, String id) {
  return switch (id) {
    'hi' => loc.chatHi,
    'good_luck' => loc.chatGoodLuck,
    'your_move' => loc.chatYourMove,
    'nice' => loc.chatNice,
    'lucky' => loc.chatLucky,
    'oops' => loc.chatOops,
    'ha_ha' => loc.chatHaHa,
    'revenge' => loc.chatRevenge,
    'coming' => loc.chatComing,
    'back_home' => loc.chatBackHome,
    'no_way' => loc.chatNoWay,
    'good_game' => loc.chatGoodGame,
    'race_me' => loc.chatRaceMe,
    'sparrow' => loc.chatSparrow,
    'sakhnoo' => loc.chatSakhnoo,
    'qalo' => loc.chatQalo,
    'whose_are_you' => loc.chatWhoseAreYou,
    _ => null,
  };
}

/// X305, section 50: the line for [id] in [loc]'s language: a built-in line,
/// else the custom words in [custom] (Arabic in Arabic, English otherwise),
/// else null.
String? quickChatLineOrCustom(
  AppLocalizations loc,
  String id,
  QuickCustomMessage? custom,
) {
  final String? builtIn = quickChatLine(loc, id);
  if (builtIn != null) {
    return builtIn;
  }
  if (custom == null || !isCustomQuickId(id)) {
    return null;
  }
  return custom.textFor(loc.localeName.split('_').first);
}

/// Every `qc_*` clip this app ships, from the built-in pools.
final Set<String> kQuickChatClipIds = <String>{
  for (final List<String> pool in kPhraseSoundPools.values) ...pool,
};

/// X305, section 50.2 item 4: the clip a custom line names, when this app
/// has it; null plays nothing.
String? customQuickSound(QuickCustomMessage? custom) {
  final String? sound = custom?.sound;
  return sound != null && kQuickChatClipIds.contains(sound) ? sound : null;
}

/// Opens the sheet over [context]. A chip tap pops the sheet, then calls
/// [onPick] once with the id. The switch is bound to [muted] both ways: the
/// screen reads it to hide the others' bubbles, the sheet writes it.
///
/// C-518 D1: [onRoute], when given, is handed the sheet's own route so the
/// caller can close that route and no other.
///
/// X249: with [typed] and [onSay] the sheet also carries the typed line field
/// under the chips. An admitted line closes the sheet like a chip does.
/// [seatName] names a seat for the hide and report rows; [ownSeat] is left
/// out of them.
///
/// X305: [catalog] hides the built-in lines switched off and adds the custom
/// lines after the built-ins; the chips follow it while the sheet is open.
/// [onSuggest], given only while seated, adds a last "Suggest a message"
/// chip that closes the sheet and opens the suggestion form over [context].
Future<void> showQuickChatSheet(
  BuildContext context, {
  required void Function(String id) onPick,
  required ValueNotifier<bool> muted,
  void Function(Route<void> route)? onRoute,
  TypedChatState? typed,
  Future<SayOutcome> Function(String text)? onSay,
  String? Function(int seat)? seatName,
  int? ownSeat,
  FeedbackService? feedback,
  List<VoiceListener> voiceReportSeats = const <VoiceListener>[],
  void Function(int seat)? onVoiceReport,
  Set<int> voiceReported = const <int>{},
  ValueListenable<QuickCatalog>? catalog,
  Future<SuggestOutcome> Function(String text)? onSuggest,
}) {
  final Future<SuggestOutcome> Function(String text)? suggest = onSuggest;
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (BuildContext sheetContext) {
      final Route<void>? route = ModalRoute.of<void>(sheetContext);
      if (route != null) {
        onRoute?.call(route);
      }
      return _QuickChatSheet(
        muted: muted,
        typed: typed,
        onSay: onSay,
        seatName: seatName ?? (int seat) => null,
        ownSeat: ownSeat,
        feedback: feedback,
        voiceReportSeats: voiceReportSeats,
        onVoiceReport: onVoiceReport,
        voiceReported: voiceReported,
        onAdmitted: () => Navigator.of(sheetContext).pop(),
        catalog: catalog,
        onSuggest: suggest == null
            ? null
            : () {
                Navigator.of(sheetContext).pop();
                if (context.mounted) {
                  showQuickSuggestDialog(
                    context,
                    onSuggest: suggest,
                    feedback: feedback,
                  );
                }
              },
        onPick: (String id) {
          Navigator.of(sheetContext).pop();
          onPick(id);
        },
      );
    },
  );
}

/// Two chip rows: the least the chip viewport may be.
const double kQuickChatMinChipViewport = 112;

double _textHeight(String text, TextStyle? style, TextScaler scaler, double w) {
  final TextPainter painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    textScaler: scaler,
  )..layout(maxWidth: w < 1 ? 1 : w);
  final double h = painter.height;
  painter.dispose();
  return h;
}

/// The height of everything the sheet pins around the chips: handle, title,
/// gaps, the mute row and the padding.
double _pinnedHeight(
  AppLocalizations loc,
  TextTheme textTheme,
  TextScaler scaler,
  double width,
) {
  final double inner = width - kSpace5 * 2;
  final double title = _textHeight(
    loc.chatSheetTitle,
    textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
    scaler,
    inner,
  );
  final double mute = _muteRowHeight(loc, textTheme, scaler, width);
  return kSpace3 +
      (kSpace1 + kSpace4) +
      title +
      kSpace3 +
      kSpace3 +
      mute +
      kSpace6;
}

double _muteRowHeight(
  AppLocalizations loc,
  TextTheme textTheme,
  TextScaler scaler,
  double width,
) {
  // Icon 24, gaps 16 and 12, the switch about 60.
  final double label = _textHeight(
    loc.chatMuteOthers,
    textTheme.bodyLarge,
    scaler,
    width - kSpace5 * 2 - 24 - kSpace4 - kSpace3 - 60,
  );
  return (label + kSpace2 * 2) < 48 ? 48 : label + kSpace2 * 2;
}

class _QuickChatSheet extends StatelessWidget {
  const _QuickChatSheet({
    required this.muted,
    required this.onPick,
    required this.typed,
    required this.onSay,
    required this.seatName,
    required this.ownSeat,
    required this.onAdmitted,
    required this.feedback,
    this.voiceReportSeats = const <VoiceListener>[],
    this.onVoiceReport,
    this.voiceReported = const <int>{},
    this.catalog,
    this.onSuggest,
  });

  /// X305: the server's view, or null for the built-in lines only.
  final ValueListenable<QuickCatalog>? catalog;

  /// X305: opens the suggestion form; null shows no suggestion chip.
  final VoidCallback? onSuggest;

  final ValueNotifier<bool> muted;
  final TypedChatState? typed;
  final Future<SayOutcome> Function(String text)? onSay;
  final String? Function(int seat) seatName;
  final int? ownSeat;
  final VoidCallback onAdmitted;
  final FeedbackService? feedback;
  final void Function(String id) onPick;

  /// X250: one "Report X's voice" button per seat, in the report path under
  /// the typed rows. Empty (the default) when the room has no voice.
  final List<VoiceListener> voiceReportSeats;
  final void Function(int seat)? onVoiceReport;
  final Set<int> voiceReported;

  /// The built-in chips not switched off, then the custom lines in the
  /// admin's order, then the suggestion chip. Rebuilt when the catalog
  /// changes while the sheet is open.
  Widget _chips(AppLocalizations loc) {
    Widget wrap(QuickCatalog view) {
      final String language = loc.localeName.split('_').first;
      return Wrap(
        spacing: kSpace2,
        runSpacing: kSpace1,
        children: [
          for (final String id in kQuickChatIds)
            if (view.builtinOn(id))
              _QuickChatChip(
                id: id,
                line: quickChatLine(loc, id) ?? '',
                emoji: quickChatEmoji(id),
                onTap: () => onPick(id),
              ),
          for (final QuickCustomMessage m in view.messages)
            _QuickChatChip(
              id: m.id,
              line: m.textFor(language),
              emoji: null,
              onTap: () => onPick(m.id),
            ),
          if (onSuggest != null)
            _SuggestChip(label: loc.quickSuggestChip, onTap: onSuggest!),
        ],
      );
    }

    final ValueListenable<QuickCatalog>? source = catalog;
    if (source == null) {
      return wrap(QuickCatalog.builtinsOnly);
    }
    return ValueListenableBuilder<QuickCatalog>(
      valueListenable: source,
      builder: (BuildContext context, QuickCatalog view, Widget? _) =>
          wrap(view),
    );
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final TextTheme textTheme = Theme.of(context).textTheme;
    final Size size = MediaQuery.sizeOf(context);
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    // The keyboard takes its share first; the sheet scrolls in what is left.
    final double keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final double maxHeight =
        (size.height - keyboard) * (scaler.scale(1.0) > 1.3 ? 0.9 : 0.7);
    final TypedChatState? typedState = typed;
    final Future<SayOutcome> Function(String text)? say = onSay;
    final bool hasTyped = typedState != null && say != null;
    // The typed field and its lines stay on screen under the chips, in a block
    // that never takes more than half of the sheet and scrolls inside
    // that, so the send button is always reachable.
    final double typedCap = (maxHeight * 0.5).floorToDouble();
    final double typedPinned = hasTyped
        ? math.min(typedCap, 110 * math.max(1.0, scaler.scale(1.0)))
        : 0;
    final double pinned =
        _pinnedHeight(loc, textTheme, scaler, size.width) + typedPinned;
    // The chips must always have room for two rows. When the pinned parts
    // leave less, the mute row scrolls with the chips so every chip stays
    // reachable.
    final bool muteInScroll = maxHeight - pinned < kQuickChatMinChipViewport;
    // With the mute row gone from the foot, the typed block may still not take
    // more than the title and the gaps leave, or the sheet would overflow.
    final double typedRoom = muteInScroll
        ? math.max(
            0,
            maxHeight -
                (pinned -
                    typedPinned -
                    _muteRowHeight(loc, textTheme, scaler, size.width)),
          )
        : typedCap;
    return Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: Material(
            key: const Key('quick-chat-sheet'),
            color: LudoColors.paper,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(kRadiusControl * 2),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                kSpace5,
                kSpace3,
                kSpace5,
                kSpace6,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: kSpace7,
                      height: kSpace1,
                      margin: const EdgeInsets.only(bottom: kSpace4),
                      decoration: BoxDecoration(
                        color: LudoColors.inkMuted.withValues(alpha: 0.3),
                        borderRadius: BorderRadius.circular(kSpace1),
                      ),
                    ),
                  ),
                  Text(
                    loc.chatSheetTitle,
                    textAlign: TextAlign.start,
                    style: textTheme.titleMedium?.copyWith(
                      color: LudoColors.ink,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: kSpace3),
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _chips(loc),
                          if (muteInScroll) ...[
                            const SizedBox(height: kSpace3),
                            _MuteRow(muted: muted, label: loc.chatMuteOthers),
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (hasTyped) ...[
                    const SizedBox(height: kSpace3),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: math.min(typedCap, typedRoom),
                      ),
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            TypedChatSection(
                              state: typedState,
                              onSay: say,
                              onAdmitted: onAdmitted,
                              feedback: feedback,
                            ),
                            TypedChatSeatRows(
                              state: typedState,
                              seatName: seatName,
                              ownSeat: ownSeat,
                            ),
                            if (voiceReportSeats.isNotEmpty &&
                                onVoiceReport != null)
                              VoiceReportRows(
                                key: const Key('voice-report-rows'),
                                seats: voiceReportSeats,
                                onReport: onVoiceReport!,
                                reported: voiceReported,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  if (!muteInScroll) ...[
                    const SizedBox(height: kSpace3),
                    _MuteRow(muted: muted, label: loc.chatMuteOthers),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// X305: the last chip, "Suggest a message". Drawn as an outlined pill with
/// a pen so it does not read as a line that would be sent.
class _SuggestChip extends StatelessWidget {
  const _SuggestChip({required this.label, required this.onTap})
    : super(key: const Key('quick-suggest-chip'));

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final TextStyle? style = Theme.of(context).textTheme.labelLarge
        ?.copyWith(color: LudoColors.action);
    return Semantics(
      button: true,
      container: true,
      label: label,
      hint: loc.quickSuggestChipHint,
      onTap: onTap,
      child: ExcludeSemantics(
        child: Material(
          color: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(kRadiusControl * 2),
            side: const BorderSide(color: LudoColors.action, width: 1.5),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(kRadiusControl * 2),
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsetsDirectional.symmetric(
                  horizontal: kSpace3,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    const Icon(
                      Icons.edit_outlined,
                      size: 18,
                      color: LudoColors.action,
                    ),
                    const SizedBox(width: kSpace2),
                    Flexible(child: Text(label, style: style)),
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

/// One preset as a [SpeechChip], keyed `quick-chat-<id>`.
class _QuickChatChip extends StatelessWidget {
  _QuickChatChip({
    required this.id,
    required this.line,
    required this.emoji,
    required this.onTap,
  }) : super(key: Key('quick-chat-$id'));

  final String id;
  final String line;
  final String? emoji;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) =>
      SpeechChip(line: line, emoji: emoji, onTap: onTap);
}

/// The switch row, laid out like the settings sheet's rows: the whole row at
/// least 48 dp tall and tappable anywhere.
class _MuteRow extends StatelessWidget {
  const _MuteRow({required this.muted, required this.label});

  final ValueNotifier<bool> muted;
  final String label;

  @override
  Widget build(BuildContext context) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    return ValueListenableBuilder<bool>(
      valueListenable: muted,
      builder: (BuildContext context, bool value, Widget? _) {
        return MergeSemantics(
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(kRadiusControl),
              onTap: () => muted.value = !value,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: const EdgeInsetsDirectional.symmetric(
                    vertical: kSpace2,
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.visibility_off_outlined,
                        color: LudoColors.ink,
                      ),
                      const SizedBox(width: kSpace4),
                      Expanded(
                        child: Text(
                          label,
                          style: textTheme.bodyLarge?.copyWith(
                            color: LudoColors.ink,
                          ),
                        ),
                      ),
                      const SizedBox(width: kSpace3),
                      Switch(
                        key: const Key('quick-chat-mute'),
                        value: value,
                        onChanged: (bool next) => muted.value = next,
                        activeThumbColor: LudoColors.action,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
