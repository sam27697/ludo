// docs/PROTOCOL.md section 50, order X305 (client half). The admin's quick
// message catalog as the server sends it, and the custom words an `emote`
// push carries. Parsing only: nothing here draws, plays or sends.

import '../typed_chat.dart' show collapseChatText;

/// Section 50.2 item 1: the shape of every custom quick message id.
final RegExp kCustomQuickIdPattern = RegExp(r'^c_[a-z0-9]{8}$');

/// True when [id] has the custom id shape of section 50.2 item 1.
bool isCustomQuickId(String id) => kCustomQuickIdPattern.hasMatch(id);

/// The one catalog view version this client reads (section 50.4 item 2).
const int kQuickCatalogVersion = 1;

/// One custom quick message: its id (null when it came on an `emote` push,
/// which carries the words without repeating the id inside `custom`), the
/// English and Arabic words and the optional clip id.
class QuickCustomMessage {
  const QuickCustomMessage({
    required this.id,
    required this.en,
    required this.ar,
    this.sound,
  });

  final String id;
  final String en;
  final String ar;

  /// One of the `qc_*` clip ids of section 50.2 item 4, or null for none.
  final String? sound;

  /// The words for a locale whose language code is [languageCode]: Arabic
  /// for `ar`, English for every other language.
  String textFor(String languageCode) => languageCode == 'ar' ? ar : en;

  /// Parses one `{id, en, ar, sound}` entry of the catalog, or null when it
  /// is not one this client can show.
  static QuickCustomMessage? fromCatalogEntry(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final Object? id = raw['id'];
    if (id is! String || !isCustomQuickId(id)) {
      return null;
    }
    return _withWords(id, raw);
  }

  /// Section 50.6 item 3: the `custom` object of an `emote` push whose
  /// `emote` is [id], or null when the push has no usable `custom`.
  static QuickCustomMessage? fromEmote(Map<String, Object?> data) {
    final Object? id = data['emote'];
    final Object? custom = data['custom'];
    if (id is! String || !isCustomQuickId(id) || custom is! Map) {
      return null;
    }
    return _withWords(id, custom);
  }

  static QuickCustomMessage? _withWords(String id, Map<dynamic, dynamic> raw) {
    final Object? en = raw['en'];
    final Object? ar = raw['ar'];
    final Object? sound = raw['sound'];
    if (en is! String || ar is! String || en.isEmpty || ar.isEmpty) {
      return null;
    }
    return QuickCustomMessage(
      id: id,
      en: en,
      ar: ar,
      sound: sound is String && sound.isNotEmpty ? sound : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is QuickCustomMessage &&
      other.id == id &&
      other.en == en &&
      other.ar == ar &&
      other.sound == sound;

  @override
  int get hashCode => Object.hash(id, en, ar, sound);
}

/// Section 50.4 item 2: what the sheet offers. [messages] are the custom
/// lines in the admin's order; [off] the built-in ids switched off.
class QuickCatalog {
  const QuickCatalog({
    this.messages = const <QuickCustomMessage>[],
    this.off = const <String>{},
  });

  /// Section 50.4 item 3: until a view arrives, and after a view this client
  /// cannot read, every built-in line is on and there is no custom line.
  static const QuickCatalog builtinsOnly = QuickCatalog();

  final List<QuickCustomMessage> messages;
  final Set<String> off;

  /// True when the built-in [id] is not switched off.
  bool builtinOn(String id) => !off.contains(id);

  /// The custom message with [id], or null.
  QuickCustomMessage? custom(String id) {
    for (final QuickCustomMessage m in messages) {
      if (m.id == id) {
        return m;
      }
    }
    return null;
  }

  /// Parses the `d` of a `quick_catalog` frame. A `v` other than
  /// [kQuickCatalogVersion], or a `messages` or `off` that is not a list,
  /// is [builtinsOnly]: a shape this client does not know is not guessed at.
  /// A single entry it cannot read is skipped; the others stay.
  static QuickCatalog parse(Map<String, Object?> data) {
    final Object? v = data['v'];
    final Object? messages = data['messages'];
    final Object? off = data['off'];
    if (v is! int || v != kQuickCatalogVersion) {
      return builtinsOnly;
    }
    if (messages is! List || off is! List) {
      return builtinsOnly;
    }
    final List<QuickCustomMessage> parsed = <QuickCustomMessage>[];
    final Set<String> seen = <String>{};
    for (final Object? entry in messages) {
      final QuickCustomMessage? m = QuickCustomMessage.fromCatalogEntry(entry);
      if (m != null && seen.add(m.id)) {
        parsed.add(m);
      }
    }
    return QuickCatalog(
      messages: List<QuickCustomMessage>.unmodifiable(parsed),
      off: Set<String>.unmodifiable(<String>{
        for (final Object? id in off)
          if (id is String) id,
      }),
    );
  }

  @override
  bool operator ==(Object other) {
    if (other is! QuickCatalog ||
        other.messages.length != messages.length ||
        other.off.length != off.length ||
        !other.off.containsAll(off)) {
      return false;
    }
    for (int i = 0; i < messages.length; i += 1) {
      if (other.messages[i] != messages[i]) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(Object.hashAll(messages), off.length);
}

/// Section 50.8 item 2: a suggestion is 1 to this many code points.
const int kSuggestMaxCodePoints = 40;

/// Section 50.8 item 2: the trimmed, collapsed text the server would take,
/// or null when it is empty, over [kSuggestMaxCodePoints] code points or
/// holds a character section 42 rule 1 bans.
String? normalizeSuggestText(String raw) {
  final String? text = collapseChatText(raw);
  if (text == null || text.isEmpty) {
    return null;
  }
  if (text.runes.length > kSuggestMaxCodePoints) {
    return null;
  }
  return text;
}

/// Section 50.8: how one `suggest_quick` ended.
enum SuggestKind {
  /// The server took the line.
  sent,

  /// `SUGGEST_LIMIT`: three in 24 hours are spent, or the list is full.
  limit,

  /// `SUGGEST_REFUSED`: the chat filter refused the text.
  refused,

  /// `SUGGEST_UNAVAILABLE`: suggestions are not taken right now.
  unavailable,

  /// `CHAT_MUTED`: typing is paused or off for this install.
  muted,

  /// `BAD_FIELD`, or text this client already knows the server refuses.
  invalid,

  /// Not seated, no connection, a timeout or any other answer.
  failed,
}

/// The answer to one suggestion. [retryMs] is `d.retry_ms` of
/// `SUGGEST_LIMIT` (null when the server gave none: the list is full).
/// [until] is `d.until` of `CHAT_MUTED`.
class SuggestOutcome {
  const SuggestOutcome({required this.kind, this.retryMs, this.until});

  final SuggestKind kind;
  final int? retryMs;
  final DateTime? until;
}

/// Maps the error [code] of a refused `suggest_quick` and its `d`.
SuggestOutcome suggestOutcomeFromError(String code, Map<String, Object?> data) {
  switch (code) {
    case 'SUGGEST_LIMIT':
      final Object? retry = data['retry_ms'];
      return SuggestOutcome(
        kind: SuggestKind.limit,
        retryMs: retry is num && retry > 0 ? retry.toInt() : null,
      );
    case 'SUGGEST_REFUSED':
      return const SuggestOutcome(kind: SuggestKind.refused);
    case 'SUGGEST_UNAVAILABLE':
      return const SuggestOutcome(kind: SuggestKind.unavailable);
    case 'CHAT_MUTED':
      final Object? until = data['until'];
      return SuggestOutcome(
        kind: SuggestKind.muted,
        until: until is num
            ? DateTime.fromMillisecondsSinceEpoch(until.toInt())
            : null,
      );
    case 'BAD_FIELD':
      return const SuggestOutcome(kind: SuggestKind.invalid);
    default:
      return const SuggestOutcome(kind: SuggestKind.failed);
  }
}
