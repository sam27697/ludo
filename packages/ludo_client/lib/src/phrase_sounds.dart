/// X251. One short sound bite per quick-chat line. The table below is the one
/// place that ties a phrase to its clips: swap a clip by changing a row here
/// and the file `android/app/src/main/res/raw/qc_<name>.wav` that
/// `tool/build_feedback_sounds.py` writes for it. The exceptions are
/// `qc_race_me.wav`, `qc_sparrow.wav` and `qc_sakhnoo.wav`: they are the
/// owner's own voice recordings kept in the repository as is, not built by
/// the tool (see `tool/sounds/SOURCES.md`).
library;

import 'dart:math' as math;

/// Quick chat id -> the sound ids it may play. Every id in kQuickChatIds has
/// a non-empty pool, and no clip id is shared between two chat ids. Sound ids
/// are `qc_<name>` and each has a clip
/// `android/app/src/main/res/raw/qc_<name>.wav`.
const Map<String, List<String>> kPhraseSoundPools = <String, List<String>>{
  // Greetings and good wishes.
  'hi': <String>['qc_hi'],
  'good_luck': <String>['qc_good_luck'],
  // A nudge to move.
  'your_move': <String>['qc_your_move'],
  'coming': <String>['qc_coming'],
  'race_me': <String>['qc_race_me'],
  // Praise.
  'nice': <String>['qc_nice'],
  'good_game': <String>['qc_good_game'],
  // Teasing.
  'lucky': <String>['qc_lucky'],
  'ha_ha': <String>['qc_ha_ha'],
  'revenge': <String>['qc_revenge'],
  'sparrow': <String>['qc_sparrow'],
  'sakhnoo': <String>['qc_sakhnoo'],
  'qalo': <String>['qc_qalo'],
  'whose_are_you': <String>['qc_whose_are_you'],
  // Sympathy and disbelief.
  'oops': <String>['qc_oops'],
  'back_home': <String>['qc_back_home'],
  'no_way': <String>['qc_no_way'],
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
