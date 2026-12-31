// Typed chat, the client half of docs/PROTOCOL.md section 42 (X249). One line
// of 1 to 80 code points is typed in the quick messages sheet, sent as `say`,
// and other players' lines come back as a `say` push that GameScreen draws in
// the header band.
//
// Privacy: nothing typed or received is written to disk, a diagnostic line or
// an error string anywhere in this file. The last line per seat is kept in
// memory only, in [TypedChatState], and goes when the room screen leaves.

import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/gen/app_localizations.dart';
import 'chat_bubble.dart' show kChatBubbleFade, kChatBubblePop;
import 'feedback.dart';
import 'player_rules.dart';
import 'refusal_mark.dart';
import 'theme.dart';

/// Section 42 rule 1: the most code points a line may hold.
const int kSayMaxCodePoints = 80;

/// How long a typed line stays up: it needs reading time. Reduced motion
/// included.
const Duration kTypedBubbleLife = Duration(milliseconds: 4500);

/// Section 42 rule 5 as amended by section 49: one admitted line per 25 s,
/// kept on the device clock.
const Duration kSayCadence = Duration(milliseconds: 25000);

/// The most the field takes at all, so a paste cannot grow without bound. The
/// counter and the send button judge the real limit of [kSayMaxCodePoints].
const int _kFieldHardCap = 400;

/// Where a report goes.
const String kReportAddress = 'support@mohamadfayad.com';

/// The subject of every report.
const String kReportSubject = 'ProveFair Ludo report';

bool _isForbiddenUnit(int c) {
  return c <= 0x1F ||
      (c >= 0x7F && c <= 0x9F) ||
      (c >= 0x202A && c <= 0x202E) ||
      (c >= 0x2066 && c <= 0x2069) ||
      (c >= 0x200B && c <= 0x200D) ||
      c == 0x2060 ||
      c == 0xFEFF;
}

/// True when [raw] holds a control character, a bidi override or isolate, or
/// a zero-width character. Section 42 rule 1.
bool hasForbiddenSayChar(String raw) {
  for (final int c in raw.runes) {
    if (_isForbiddenUnit(c)) {
      return true;
    }
  }
  return false;
}

final RegExp _spaceRun = RegExp(r'[    -   　]+');

/// The trimmed text with every run of spaces folded to one space, or null
/// when a control character sits inside it. No length judgement.
String? _collapse(String raw) {
  // The raw string is judged first: trim() strips U+FEFF and the controls
  // at the ends, which must not let them through.
  if (hasForbiddenSayChar(raw)) {
    return null;
  }
  final String trimmed = raw.trim();
  return trimmed.replaceAll(_spaceRun, ' ');
}

/// The trimmed text with every run of spaces folded to one space, or null
/// when it holds a forbidden character (section 42 rule 1). No length
/// judgement. Section 50.8 suggestions use the same rule.
String? collapseChatText(String raw) => _collapse(raw);

/// Section 42 rule 1. The collapsed text the server would relay, or null when
/// it is empty after trim, holds a forbidden character, or is over
/// [kSayMaxCodePoints] code points. An emoji is one code point.
String? normalizeSayText(String raw) {
  final String? text = _collapse(raw);
  if (text == null || text.isEmpty) {
    return null;
  }
  if (text.runes.length > kSayMaxCodePoints) {
    return null;
  }
  return text;
}

/// How a `say` request ended.
enum SayKind { admitted, rateLimited, blocked, muted, unavailable, failed }

/// The answer to one `say`. [state] is the server's `d.state` (warned, muted
/// or off) and [until] is built from `d.until` epoch milliseconds.
class SayOutcome {
  const SayOutcome({required this.kind, this.retryMs, this.state, this.until});

  final SayKind kind;
  final int? retryMs;
  final String? state;
  final DateTime? until;
}

/// Maps a server error [code] and its `d` to an outcome. Any code this table
/// does not know is [SayKind.failed].
SayOutcome sayOutcomeFromError(String code, Map<String, Object?> data) {
  final Object? stateValue = data['state'];
  final String? state = stateValue is String ? stateValue : null;
  final Object? untilValue = data['until'];
  final DateTime? until = untilValue is num
      ? DateTime.fromMillisecondsSinceEpoch(untilValue.toInt())
      : null;
  switch (code) {
    case 'RATE_LIMITED':
      final Object? retry = data['retry_ms'];
      return SayOutcome(
        kind: SayKind.rateLimited,
        retryMs: retry is num ? retry.toInt() : null,
      );
    case 'CHAT_BLOCKED':
      return SayOutcome(kind: SayKind.blocked, state: state, until: until);
    case 'CHAT_MUTED':
      return SayOutcome(kind: SayKind.muted, state: state, until: until);
    case 'CHAT_UNAVAILABLE':
      return const SayOutcome(kind: SayKind.unavailable);
    default:
      return const SayOutcome(kind: SayKind.failed);
  }
}

bool _isStrongRtl(int c) {
  return (c >= 0x0590 && c <= 0x08FF) ||
      (c >= 0xFB1D && c <= 0xFDFF) ||
      (c >= 0xFE70 && c <= 0xFEFF);
}

bool _isLatinLetter(int c) {
  return (c >= 0x41 && c <= 0x5A) ||
      (c >= 0x61 && c <= 0x7A) ||
      (c >= 0xC0 && c <= 0x24F) ||
      (c >= 0x370 && c <= 0x58F);
}

/// The direction [text] reads in by its first letter: right to left for an
/// Arabic or Hebrew script, left to right otherwise.
TextDirection sayDirectionOf(String text) {
  for (final int c in text.runes) {
    if (_isStrongRtl(c)) {
      return TextDirection.rtl;
    }
    if (_isLatinLetter(c)) {
      return TextDirection.ltr;
    }
  }
  return TextDirection.ltr;
}

/// One line another seat typed, as received.
class TypedLine {
  const TypedLine({required this.text, required this.at});

  final String text;
  final DateTime at;
}

/// What the room screen remembers about typed chat for as long as it is up:
/// the cadence, the mute the server last reported, the last line per seat and
/// which seats are hidden. Memory only. Nothing here is saved.
class TypedChatState extends ChangeNotifier {
  DateTime? _restUntil;
  DateTime? _mutedUntil;
  bool _off = false;
  final Map<int, TypedLine> _lines = <int, TypedLine>{};
  final Set<int> _hidden = <int>{};
  String _draft = '';

  /// What the player has typed and not sent. Held in memory only, so the
  /// sheet can close and open again without losing it. Cleared when a line is
  /// admitted.
  String get draft => _draft;

  /// Keeps [text] as the draft. Does not notify: the field that owns it is the
  /// only reader while it is up.
  void holdDraft(String text) {
    _draft = text;
  }

  /// The instant the next line may go, on the device clock, or null.
  DateTime? get restUntil => _restUntil;

  /// The instant a mute ends, or null.
  DateTime? get mutedUntil => _mutedUntil;

  /// True once the server said typing is off for this install.
  bool get off => _off;

  /// The seats that have typed a line this session, lowest first.
  List<int> get seats => (_lines.keys.toList()..sort());

  TypedLine? lineOf(int seat) => _lines[seat];

  bool isHidden(int seat) => _hidden.contains(seat);

  Set<int> get hiddenSeats => Set<int>.unmodifiable(_hidden);

  /// How long the send button still rests at [now], or null.
  Duration? restLeft(DateTime now) {
    final DateTime? until = _restUntil;
    if (until == null || !until.isAfter(now)) {
      return null;
    }
    return until.difference(now);
  }

  /// How long the mute still runs at [now], or null.
  Duration? muteLeft(DateTime now) {
    final DateTime? until = _mutedUntil;
    if (until == null || !until.isAfter(now)) {
      return null;
    }
    return until.difference(now);
  }

  /// Takes what the server answered.
  void apply(SayOutcome outcome, DateTime now) {
    switch (outcome.kind) {
      case SayKind.admitted:
        _restUntil = now.add(kSayCadence);
      case SayKind.rateLimited:
        final int ms = outcome.retryMs ?? kSayCadence.inMilliseconds;
        _restUntil = now.add(Duration(milliseconds: ms < 0 ? 0 : ms));
      case SayKind.blocked:
      case SayKind.muted:
        if (outcome.state == 'off') {
          _off = true;
          _mutedUntil = null;
        } else if (outcome.state == 'muted') {
          _mutedUntil = outcome.until;
        }
      case SayKind.unavailable:
      case SayKind.failed:
        break;
    }
    notifyListeners();
  }

  /// A line arrived from [seat].
  void noteLine(int seat, String text, DateTime at) {
    _lines[seat] = TypedLine(text: text, at: at);
    notifyListeners();
  }

  /// The occupant of [seat] changed: the hide flag and the remembered line of
  /// the person who sat there go, so the next person starts unhidden and a
  /// report never names them for the last one's words.
  void forgetSeat(int seat) {
    final bool hadHide = _hidden.remove(seat);
    final bool hadLine = _lines.remove(seat) != null;
    if (hadHide || hadLine) {
      notifyListeners();
    }
  }

  void setHidden(int seat, bool hidden) {
    final bool changed = hidden ? _hidden.add(seat) : _hidden.remove(seat);
    if (changed) {
      notifyListeners();
    }
  }
}

/// The mail the Report button opens: to [kReportAddress], subject
/// [kReportSubject], and a body holding the player's name, the last line and
/// the time.
Uri buildReportUri({required String body}) {
  final String query =
      'subject=${Uri.encodeComponent(kReportSubject)}'
      '&body=${Uri.encodeComponent(body)}';
  return Uri(scheme: 'mailto', path: kReportAddress, query: query);
}

/// The typed line in the header band: the same paper pill with the seat
/// colour border as the quick message bubble, up to two lines, ellipsised,
/// drawn in the direction of its own script. Lives [kTypedBubbleLife] and
/// starts over when [serial] changes. The root key is `end-card-chat-<seat>`,
/// the same as the quick message bubble, so only one of them is ever up.
class TypedChatBubble extends StatefulWidget {
  TypedChatBubble({
    required this.seat,
    required this.name,
    required this.text,
    required this.label,
    required this.serial,
    required this.maxWidth,
  }) : super(key: Key('end-card-chat-$seat'));

  final int seat;
  final String name;
  final String text;
  final String label;
  final int serial;
  final double maxWidth;

  @override
  State<TypedChatBubble> createState() => _TypedChatBubbleState();
}

class _TypedChatBubbleState extends State<TypedChatBubble>
    with SingleTickerProviderStateMixin {
  late final AnimationController _clock;

  @override
  void initState() {
    super.initState();
    _clock = AnimationController(vsync: this, duration: kTypedBubbleLife)
      ..forward();
  }

  @override
  void didUpdateWidget(covariant TypedChatBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.serial != widget.serial) {
      _clock.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  static double _scaleAt(double ms) {
    final double t = (ms / kChatBubblePop.inMilliseconds).clamp(0.0, 1.0);
    return 0.6 + 0.4 * Curves.easeOutBack.transform(t);
  }

  static double _opacityAt(double ms) {
    final double fadeStart = (kTypedBubbleLife - kChatBubbleFade).inMilliseconds
        .toDouble();
    if (ms <= fadeStart) {
      return 1;
    }
    final double u = ((ms - fadeStart) / kChatBubbleFade.inMilliseconds).clamp(
      0.0,
      1.0,
    );
    return 1 - u;
  }

  @override
  Widget build(BuildContext context) {
    final bool reduced = MediaQuery.disableAnimationsOf(context);
    final TextScaler scaler = MediaQuery.textScalerOf(context)
        .clamp(maxScaleFactor: 1.3);
    final Color seatColor =
        LudoColors.seats[widget.seat.clamp(0, LudoColors.seats.length - 1)];
    final TextStyle? base = Theme.of(context).textTheme.labelLarge
        ?.copyWith(color: LudoColors.ink);
    final TextStyle ambient = DefaultTextStyle.of(context).style;
    final TextStyle nameStyle = ambient.merge(
      base?.copyWith(fontWeight: FontWeight.w700),
    );
    final TextStyle lineStyle = ambient.merge(
      base?.copyWith(fontWeight: FontWeight.w500),
    );
    return Semantics(
      container: true,
      liveRegion: true,
      label: widget.label,
      child: ExcludeSemantics(
        child: AnimatedBuilder(
          animation: _clock,
          builder: (BuildContext context, Widget? child) {
            final double ms = _clock.value * kTypedBubbleLife.inMilliseconds;
            return Opacity(
              opacity: reduced ? 1 : _opacityAt(ms),
              child: Transform.scale(
                scale: reduced ? 1 : _scaleAt(ms),
                child: child,
              ),
            );
          },
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: widget.maxWidth),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: LudoColors.paperElevated,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: seatColor, width: 2),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: LudoColors.ink.withValues(alpha: 0.25),
                    blurRadius: 6,
                    offset: const Offset(0, 1),
                  ),
                ],
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Text.rich(
                  TextSpan(
                    children: <InlineSpan>[
                      if (widget.name.isNotEmpty)
                        TextSpan(text: '${widget.name}: ', style: nameStyle),
                      TextSpan(text: widget.text, style: lineStyle),
                    ],
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.start,
                  textDirection: sayDirectionOf(widget.text),
                  textScaler: scaler,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A short side to side shake, restarted when [serial] changes. Motion off
/// draws nothing here; the caller shows a mark instead.
class _Shake extends StatefulWidget {
  const _Shake({super.key, required this.serial, required this.child});

  final int serial;
  final Widget child;

  @override
  State<_Shake> createState() => _ShakeState();
}

class _ShakeState extends State<_Shake> with SingleTickerProviderStateMixin {
  late final AnimationController _shake;

  @override
  void initState() {
    super.initState();
    _shake = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
      value: 1,
    );
  }

  @override
  void didUpdateWidget(_Shake oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.serial != oldWidget.serial &&
        !MediaQuery.disableAnimationsOf(context)) {
      _shake.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _shake.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _shake,
      child: widget.child,
      builder: (BuildContext context, Widget? staticChild) {
        final double t = _shake.value;
        final double dx = math.sin(t * math.pi * 4) * 8 * (1 - t);
        return Transform.translate(offset: Offset(dx, 0), child: staticChild);
      },
    );
  }
}

/// The typed part of the quick messages sheet: the field, the send button, the
/// state lines under it, and a hide switch and a Report button for every other
/// seat that has typed this session. While the player rules are not accepted,
/// they stand where the field would.
class TypedChatSection extends StatefulWidget {
  const TypedChatSection({
    super.key,
    required this.state,
    required this.onSay,
    required this.onAdmitted,
    this.feedback,
    this.rulesOrigin,
    this.openUrl,
  });

  final TypedChatState state;

  /// Sends one line and answers what the server said.
  final Future<SayOutcome> Function(String text) onSay;

  /// Called once after an admitted line, with the draft already cleared. The
  /// sheet closes itself here.
  final VoidCallback onAdmitted;

  /// The service of the screen that opened the sheet. A sheet route can sit
  /// outside the scope the screen lives in, so the screen hands its own.
  final FeedbackService? feedback;

  /// The server whose rules page is linked, and how the link is opened.
  final Uri? rulesOrigin;
  final Future<bool> Function(Uri url)? openUrl;

  @override
  State<TypedChatSection> createState() => _TypedChatSectionState();
}

class _TypedChatSectionState extends State<TypedChatSection> {
  final TextEditingController _field = TextEditingController();
  Timer? _ticker;
  bool _sending = false;
  bool _warned = false;
  bool _unavailable = false;
  bool _notSent = false;
  bool _mutedNow = false;
  int _shakeSerial = 0;
  int _sendShakeSerial = 0;
  bool _mark = false;
  Timer? _markTimer;
  final FocusNode _focus = FocusNode();

  /// Whether the player rules are accepted; null until the answer is read.
  bool? _agreed;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onState);
    final String held = widget.state.draft;
    _field.value = TextEditingValue(
      text: held,
      selection: TextSelection.collapsed(offset: held.length),
    );
    _field.addListener(_onDraft);
    _ensureTicker();
    unawaited(_readRules());
  }

  Future<void> _readRules() async {
    final bool agreed = await playerRulesAgreed();
    if (mounted) {
      setState(() => _agreed = agreed);
    }
  }

  void _agree() {
    (widget.feedback ?? FeedbackScope.of(context)).play(FeedbackCue.tap);
    unawaited(agreePlayerRules());
    setState(() => _agreed = true);
    // The field is built in this frame; it can take the focus after it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _focus.requestFocus();
      }
    });
  }

  @override
  void didUpdateWidget(covariant TypedChatSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state) {
      oldWidget.state.removeListener(_onState);
      widget.state.addListener(_onState);
    }
  }

  @override
  void dispose() {
    widget.state.removeListener(_onState);
    _ticker?.cancel();
    _markTimer?.cancel();
    _field.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onState() {
    if (!mounted) {
      return;
    }
    setState(() {});
    _ensureTicker();
  }

  void _onDraft() {
    if (!mounted) {
      return;
    }
    widget.state.holdDraft(_field.text);
    // A new edit takes the warning down; the counter speaks for itself.
    setState(() {
      _notSent = false;
      _mutedNow = false;
      if (_warned) {
        _warned = false;
      }
      if (_unavailable) {
        _unavailable = false;
      }
    });
  }

  bool _pending(DateTime now) {
    return widget.state.restLeft(now) != null ||
        widget.state.muteLeft(now) != null;
  }

  void _ensureTicker() {
    if (!_pending(clock.now())) {
      _ticker?.cancel();
      _ticker = null;
      return;
    }
    _ticker ??= Timer.periodic(const Duration(seconds: 1), (Timer timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {});
      if (!_pending(clock.now())) {
        timer.cancel();
        _ticker = null;
      }
    });
  }

  bool get _resting => widget.state.restLeft(clock.now()) != null;
  bool get _muted => widget.state.muteLeft(clock.now()) != null;

  void _refuse({bool onSend = false}) {
    (widget.feedback ?? FeedbackScope.of(context)).play(FeedbackCue.invalidTap);
    if (MediaQuery.disableAnimationsOf(context)) {
      _markTimer?.cancel();
      setState(() => _mark = true);
      _markTimer = Timer(kRefusalMarkLife, () {
        _markTimer = null;
        if (mounted) {
          setState(() => _mark = false);
        }
      });
      return;
    }
    setState(() {
      if (onSend) {
        _sendShakeSerial += 1;
      } else {
        _shakeSerial += 1;
      }
    });
  }

  Future<void> _send() async {
    if (_sending) {
      return;
    }
    final String draft = _field.text;
    if (_agreed != true ||
        _resting ||
        _muted ||
        widget.state.off ||
        normalizeSayText(draft) == null) {
      _refuse();
      return;
    }
    // Taken before the wait: the sheet can be gone when the answer lands, and
    // the cue for the outcome is still owed.
    final FeedbackService feedback =
        widget.feedback ?? FeedbackScope.of(context);
    setState(() {
      _sending = true;
      _warned = false;
      _unavailable = false;
      _notSent = false;
      _mutedNow = false;
    });
    final SayOutcome outcome = await widget.onSay(draft);
    widget.state.apply(outcome, clock.now());
    if (outcome.kind == SayKind.admitted) {
      widget.state.holdDraft('');
    }
    if (!mounted) {
      _cueWithoutSheet(outcome, feedback);
      return;
    }
    setState(() => _sending = false);
    switch (outcome.kind) {
      case SayKind.admitted:
        _field.clear();
        feedback.play(FeedbackCue.tap);
        widget.onAdmitted();
      case SayKind.rateLimited:
        _refuse();
      case SayKind.blocked:
        if (outcome.state == 'warned') {
          setState(() => _warned = true);
        }
        _noteMuteNow(outcome);
        feedback.play(FeedbackCue.chatRefused);
      case SayKind.muted:
        _noteMuteNow(outcome);
        feedback.play(FeedbackCue.chatRefused);
      case SayKind.unavailable:
        setState(() => _unavailable = true);
        feedback.play(FeedbackCue.invalidTap);
      case SayKind.failed:
        setState(() => _notSent = true);
        _refuse(onSend: true);
    }
    _ensureTicker();
  }

  /// The same cue the open sheet would have played, for an answer that lands
  /// after the sheet is gone.
  void _cueWithoutSheet(SayOutcome outcome, FeedbackService feedback) {
    switch (outcome.kind) {
      case SayKind.admitted:
        feedback.play(FeedbackCue.tap);
      case SayKind.blocked:
      case SayKind.muted:
        feedback.play(FeedbackCue.chatRefused);
      case SayKind.rateLimited:
      case SayKind.unavailable:
      case SayKind.failed:
        feedback.play(FeedbackCue.invalidTap);
    }
  }

  /// A mute the device clock does not show as running still gets a line.
  void _noteMuteNow(SayOutcome outcome) {
    if (outcome.state != 'muted') {
      return;
    }
    final DateTime? until = outcome.until;
    if (until == null || !until.isAfter(clock.now())) {
      setState(() => _mutedNow = true);
    }
  }

  String _clockText(AppLocalizations loc, DateTime until) {
    final MaterialLocalizations material = MaterialLocalizations.of(context);
    final DateTime local = until.toLocal();
    final String time = material.formatTimeOfDay(TimeOfDay.fromDateTime(local));
    final DateTime now = clock.now();
    final bool sameDay =
        local.year == now.year &&
        local.month == now.month &&
        local.day == now.day;
    return sameDay ? time : '${material.formatShortDate(local)} $time';
  }

  String _leftText(Duration left) {
    final int total = (left.inMilliseconds + 999) ~/ 1000;
    final int h = total ~/ 3600;
    final int m = (total % 3600) ~/ 60;
    final int s = total % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
  }

  Widget _cannot(String text, {Key? key}) {
    final TextStyle? style = Theme.of(context).textTheme.bodyMedium
        ?.copyWith(color: LudoColors.error, height: 1.5);
    return Row(
      key: key,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const Padding(
          padding: EdgeInsets.only(top: 2),
          child: Icon(Icons.close_rounded, size: 18, color: LudoColors.error),
        ),
        const SizedBox(width: kSpace2),
        Expanded(child: Text(text, style: style)),
      ],
    );
  }

  Widget _quiet(String text, {Key? key}) {
    return Text(
      text,
      key: key,
      style: Theme.of(context).textTheme.bodyMedium
          ?.copyWith(color: LudoColors.inkMuted, height: 1.5),
    );
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final TextTheme textTheme = Theme.of(context).textTheme;
    final DateTime now = clock.now();
    final Duration? restLeft = widget.state.restLeft(now);
    final Duration? muteLeft = widget.state.muteLeft(now);
    final bool off = widget.state.off;
    // Until the rules answer is read the field is there but takes nothing.
    final bool locked = off || muteLeft != null || _agreed == null;
    // Off or muted shows that line only; there is nothing to accept yet.
    final bool askRules = _agreed == false && !off && muteLeft == null;
    final String draft = _field.text;
    final String? collapsed = _collapse(draft);
    final int count = collapsed == null
        ? draft.runes.length
        : collapsed.runes.length;
    final bool bad = collapsed == null || count > kSayMaxCodePoints;
    final bool canSend =
        !locked && restLeft == null && !_sending && !bad && count > 0;

    final List<Widget> status = <Widget>[];
    if (off) {
      status.add(_cannot(loc.typedChatOff, key: const Key('typed-chat-off')));
    } else if (muteLeft != null) {
      final DateTime until = widget.state.mutedUntil!;
      status.add(
        _cannot(
          '${loc.typedChatMutedUntil(_clockText(loc, until))}. '
          '${loc.typedChatMutedLeft(_leftText(muteLeft))}',
          key: const Key('typed-chat-muted'),
        ),
      );
    } else if (_warned) {
      status.add(
        _cannot(loc.typedChatWarned, key: const Key('typed-chat-warned')),
      );
    } else if (_unavailable) {
      status.add(
        _cannot(
          loc.typedChatUnavailable,
          key: const Key('typed-chat-unavailable'),
        ),
      );
    } else if (_notSent) {
      status.add(
        _cannot(loc.typedChatNotSent, key: const Key('typed-chat-not-sent')),
      );
    }
    if (!off && muteLeft == null && _mutedNow) {
      status.add(
        _cannot(loc.typedChatMutedNow, key: const Key('typed-chat-muted-now')),
      );
    }
    if (!locked && restLeft != null) {
      status.add(
        _quiet(
          loc.typedChatNextIn((restLeft.inMilliseconds + 999) ~/ 1000),
          key: const Key('typed-chat-resting'),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (askRules) _rulesBlock(loc),
        if (!off && !askRules)
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Expanded(
                child: _Shake(
                  serial: _shakeSerial,
                  child: TextField(
                    key: const Key('typed-chat-field'),
                    controller: _field,
                    focusNode: _focus,
                    enabled: !locked,
                    maxLines: 1,
                    scrollPadding: EdgeInsets.zero,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _send(),
                    inputFormatters: <TextInputFormatter>[
                      LengthLimitingTextInputFormatter(_kFieldHardCap),
                    ],
                    style: textTheme.bodyLarge?.copyWith(color: LudoColors.ink),
                    decoration: InputDecoration(
                      hintText: loc.typedChatHint,
                      filled: true,
                      fillColor: LudoColors.paperElevated,
                      isDense: false,
                      contentPadding: const EdgeInsetsDirectional.symmetric(
                        horizontal: kSpace4,
                        vertical: kSpace3,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(24),
                        borderSide: const BorderSide(
                          color: LudoColors.inkMuted,
                          width: 1.5,
                        ),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(24),
                        borderSide: BorderSide(
                          color: bad ? LudoColors.error : LudoColors.inkMuted,
                          width: 1.5,
                        ),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(24),
                        borderSide: BorderSide(
                          color: bad ? LudoColors.error : LudoColors.action,
                          width: 2,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: kSpace2),
              _sendButton(loc, canSend),
            ],
          ),
        if (!off && !askRules) ...<Widget>[
          const SizedBox(height: kSpace1),
          _counter(loc, count, bad, locked),
        ],
        for (final Widget line in status) ...<Widget>[
          const SizedBox(height: kSpace2),
          line,
        ],
      ],
    );
  }

  Widget _rulesBlock(AppLocalizations loc) {
    return KeyedSubtree(
      key: const Key('typed-chat-rules'),
      child: PlayerRulesNote(
        origin: widget.rulesOrigin,
        openUrl: widget.openUrl,
        feedback: widget.feedback,
        textColor: LudoColors.ink,
        linkColor: LudoColors.action,
        action: FilledButton.icon(
          key: const Key('typed-chat-agree'),
          onPressed: _agree,
          style: FilledButton.styleFrom(
            backgroundColor: LudoColors.action,
            foregroundColor: LudoColors.actionOn,
            minimumSize: const Size(48, 48),
          ),
          icon: const Icon(Icons.check_rounded),
          label: Text(loc.photoRulesAgree, textAlign: TextAlign.center),
        ),
      ),
    );
  }

  Widget _sendButton(AppLocalizations loc, bool canSend) {
    final Widget button = SizedBox(
      width: 48,
      height: 48,
      child: IconButton(
        key: const Key('typed-chat-send'),
        style: IconButton.styleFrom(
          minimumSize: const Size(48, 48),
          backgroundColor: canSend ? LudoColors.action : Colors.transparent,
          foregroundColor: LudoColors.actionOn,
          disabledForegroundColor: LudoColors.inkMuted.withValues(alpha: 0.6),
        ),
        tooltip: loc.typedChatSend,
        onPressed: canSend ? _send : null,
        icon: const Icon(Icons.send_rounded),
      ),
    );
    // A disabled button takes no tap of its own; the layer under it turns the
    // tap into a refusal that is seen and felt.
    return _Shake(
      key: const Key('typed-chat-send-shake'),
      serial: _sendShakeSerial,
      child: Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: canSend ? null : _refuse,
            child: button,
          ),
          if (_mark)
            const Positioned.fill(
              child: RefusalMark(
                shape: BoxShape.rectangle,
                borderRadius: BorderRadius.all(Radius.circular(24)),
              ),
            ),
        ],
      ),
    );
  }

  Widget _counter(AppLocalizations loc, int count, bool bad, bool locked) {
    final TextStyle? style = Theme.of(context).textTheme.bodySmall?.copyWith(
      color: bad ? LudoColors.error : LudoColors.inkMuted,
      height: 1.5,
      fontWeight: bad ? FontWeight.w700 : FontWeight.w400,
    );
    return Row(
      key: const Key('typed-chat-counter'),
      mainAxisAlignment: MainAxisAlignment.end,
      children: <Widget>[
        if (bad) ...<Widget>[
          const Icon(Icons.close_rounded, size: 16, color: LudoColors.error),
          const SizedBox(width: kSpace1),
          Flexible(
            child: Text(loc.typedChatBad(kSayMaxCodePoints), style: style),
          ),
          const SizedBox(width: kSpace2),
        ],
        Text(loc.typedChatCounter(count, kSayMaxCodePoints), style: style),
      ],
    );
  }
}

/// One hide switch and one Report button for every other seat that has typed
/// a line this session. Sits in the scrolling part of the sheet.
class TypedChatSeatRows extends StatefulWidget {
  const TypedChatSeatRows({
    super.key,
    required this.state,
    required this.seatName,
    required this.ownSeat,
  });

  final TypedChatState state;
  final String? Function(int seat) seatName;
  final int? ownSeat;

  @override
  State<TypedChatSeatRows> createState() => _TypedChatSeatRowsState();
}

class _TypedChatSeatRowsState extends State<TypedChatSeatRows> {
  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onState);
  }

  @override
  void didUpdateWidget(covariant TypedChatSeatRows oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state) {
      oldWidget.state.removeListener(_onState);
      widget.state.addListener(_onState);
    }
  }

  @override
  void dispose() {
    widget.state.removeListener(_onState);
    super.dispose();
  }

  void _onState() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _report(AppLocalizations loc, int seat) async {
    final TypedLine? line = widget.state.lineOf(seat);
    if (line == null) {
      return;
    }
    final String body = loc.typedChatReportBody(
      widget.seatName(seat) ?? '',
      line.text,
      line.at.toUtc().toIso8601String(),
    );
    final Uri uri = buildReportUri(body: body);
    bool opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } on PlatformException {
      opened = false;
    } on ArgumentError {
      opened = false;
    }
    if (!opened && mounted) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(loc.typedChatReportFailed)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final List<int> others = widget.state.seats
        .where(
          (int seat) =>
              seat != widget.ownSeat &&
              (widget.seatName(seat) ?? '').isNotEmpty,
        )
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (final int seat in others) ...<Widget>[
          const SizedBox(height: kSpace2),
          _otherRow(loc, seat),
        ],
      ],
    );
  }

  Widget _otherRow(AppLocalizations loc, int seat) {
    final String name = widget.seatName(seat) ?? '';
    final bool hidden = widget.state.isHidden(seat);
    final TextTheme textTheme = Theme.of(context).textTheme;
    return Row(
      children: <Widget>[
        Expanded(
          child: MergeSemantics(
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(kRadiusControl),
                onTap: () => widget.state.setHidden(seat, !hidden),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          loc.typedChatHide(name),
                          style: textTheme.bodyLarge?.copyWith(
                            color: LudoColors.ink,
                          ),
                        ),
                      ),
                      const SizedBox(width: kSpace2),
                      Switch(
                        key: Key('typed-chat-hide-$seat'),
                        value: hidden,
                        onChanged: (bool next) =>
                            widget.state.setHidden(seat, next),
                        activeThumbColor: LudoColors.action,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        TextButton(
          key: Key('typed-chat-report-$seat'),
          style: TextButton.styleFrom(
            minimumSize: const Size(48, 48),
            foregroundColor: LudoColors.error,
          ),
          onPressed: () => _report(loc, seat),
          child: Text(
            loc.typedChatReport,
            semanticsLabel: loc.typedChatReportName(name),
          ),
        ),
      ],
    );
  }
}
