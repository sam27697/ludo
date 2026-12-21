// docs/PROTOCOL.md section 25. The quick messages: seventeen preset ids sent
// as ids, never as text, and the per-seat cadence that keeps them a rule of
// the table rather than a way to flood it.
//
// The server knows only the ids. The words in each language belong to the
// client, so nothing here stores or forwards anything a player typed.

import 'chat_filter.dart' show hasBannedChatCharacter;

/// The seventeen ids of section 25 rule 1 and section 41, in the sheet's order. Ids are
/// permanent: one is never renamed or reused for a different line.
const Set<String> emoteIds = <String>{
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
};

/// Section 25 rule 3: the least time between two admitted emotes from one
/// seat.
const Duration emoteMinGap = Duration(milliseconds: 3000);

/// Section 25 rule 3: the window the per-seat count is taken over.
const Duration emoteWindow = Duration(milliseconds: 60000);

/// Section 25 rule 3: how many emotes one seat may have admitted inside
/// [emoteWindow].
const int emoteWindowLimit = 10;

/// Admits or refuses one emote against [admitted], the moments this seat's
/// earlier emotes were admitted, oldest first. Records [now] and returns
/// true only when at least [emoteMinGap] has passed since the last one and
/// fewer than [emoteWindowLimit] fall inside the [emoteWindow] before
/// [now]. A refused call leaves [admitted] as it was apart from dropping
/// entries too old to matter, so a rejected emote counts toward neither
/// bound and never pushes the next admit further out.
bool admitEmote(List<DateTime> admitted, DateTime now) {
  admitted.removeWhere((DateTime t) => now.difference(t) >= emoteWindow);
  if (admitted.isNotEmpty && now.difference(admitted.last) < emoteMinGap) {
    return false;
  }
  if (admitted.length >= emoteWindowLimit) {
    return false;
  }
  admitted.add(now);
  return true;
}

/// Section 42 item 5 as amended by section 49: the least time between two
/// admitted typed lines from one seat, measured from the last admitted one.
const Duration sayMinGap = Duration(milliseconds: 25000);

/// Section 42 item 1: the longest typed line, in Unicode code points.
const int sayMaxCodePoints = 80;

/// Section 42 item 1: the typed line a `say` carries, trimmed with runs of
/// whitespace collapsed to one space, or null when [raw] is not a string or
/// breaks the payload rule: 1 to [sayMaxCodePoints] code points, no control
/// character (U+0000-U+001F, U+007F-U+009F), no bidi override or isolate
/// (U+202A-U+202E, U+2066-U+2069), no zero-width character (U+200B-U+200D,
/// U+2060, U+FEFF) and no unpaired surrogate. The check runs on the raw text
/// before the collapse, so a newline or a tab is refused, not folded.
String? checkedSayText(Object? raw) {
  if (raw is! String) {
    return null;
  }
  if (hasBannedChatCharacter(raw)) {
    return null;
  }
  final String collapsed = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
  final int count = collapsed.runes.length;
  if (count < 1 || count > sayMaxCodePoints) {
    return null;
  }
  return collapsed;
}
