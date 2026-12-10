/// X251. One short sound bite per quick-chat line. The table below is the one
/// place that ties a phrase to its clips: swap a clip by changing a row here
/// and the file `android/app/src/main/res/raw/qc_<name>.wav` that
/// `tool/build_feedback_sounds.py` writes for it. The one exception is
/// `qc_race_me.wav`: it is a voice recording kept in the repository as is,
/// not built by the tool (see `tool/sounds/SOURCES.md`).
library;

import 'dart:math' as math;

/// Quick chat id -> the sound ids it may play. Every id in kQuickChatIds has
/// a non-empty pool. Sound ids are `qc_<name>` and each has a clip
/// `android/app/src/main/res/raw/qc_<name>.wav`.
const Map<String, List<String>> kPhraseSoundPools = <String, List<String>>{
  // Greetings and good wishes.
  'hi': <String>['qc_hello', 'qc_hello2'],
  'good_luck': <String>['qc_hello', 'qc_ding'],
  // A nudge to move.
  'your_move': <String>['qc_pop', 'qc_pop2'],
  'coming': <String>['qc_whoosh', 'qc_pop'],
  'race_me': <String>['qc_race_me'],
  // Praise.
  'nice': <String>['qc_ding', 'qc_ding2'],
  'good_game': <String>['qc_cheer', 'qc_cheer2'],
  // Teasing.
  'lucky': <String>['qc_tease', 'qc_tease2'],
  'ha_ha': <String>['qc_tease', 'qc_tease2', 'qc_tease3'],
  'revenge': <String>['qc_tease3', 'qc_whoosh'],
  'sparrow': <String>['qc_tease', 'qc_tease3'],
  'sakhnoo': <String>['qc_cheer3', 'qc_tease3'],
  'qalo': <String>['qc_tease2', 'qc_tease3'],
  'whose_are_you': <String>['qc_tease', 'qc_tease2'],
  // Sympathy and disbelief.
  'oops': <String>['qc_aww', 'qc_aww2'],
  'back_home': <String>['qc_aww', 'qc_tease'],
  'no_way': <String>['qc_aww2', 'qc_tease2'],
};

/// Implemented by a FeedbackService that can also play a phrase bite.
abstract class PhraseSoundPlayer {
  void playPhrase(String soundId);
}

/// Picks one sound id from the pool of [quickChatId], or null if the id has no pool.
String? pickPhraseSound(String quickChatId, math.Random random) {
  final List<String>? pool = kPhraseSoundPools[quickChatId];
  if (pool == null || pool.isEmpty) {
    return null;
  }
  return pool[random.nextInt(pool.length)];
}
