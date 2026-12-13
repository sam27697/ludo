// Order 766 (X250): the `voice_state` reading the screen draws from, and
// the five voice feedback ids, checked against docs/PROTOCOL.md section
// 46.2 and DESIGN-X250 section 4.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/net/voice_state.dart';

const String _mainActivity =
    'android/app/src/main/kotlin/app/fayad/ludo/MainActivity.kt';

String _block(String source, String name) {
  final int start = source.indexOf('val $name');
  if (start == -1) {
    throw StateError('$name is not in MainActivity.kt');
  }
  final int end = source.indexOf('\n    )', start);
  return source.substring(start, end);
}

String? _entry(String block, String id) =>
    RegExp('"$id"\\s+to\\s+([^\\n]+?),?\\n').firstMatch('$block\n')?.group(1);

void main() {
  group('VoiceState.tryParse', () {
    test('reads pairs, mic_on and unavailable', () {
      final VoiceState? s = VoiceState.tryParse(<String, Object?>{
        'pairs': <Object?>[
          <String, Object?>{'from': 0, 'to': 1, 'state': 'accepted'},
          <String, Object?>{'from': 1, 'to': 0, 'state': 'declined'},
          <String, Object?>{'from': 0, 'to': 3, 'state': 'asked'},
        ],
        'mic_on': <Object?>[1],
        'unavailable': <Object?>[2],
      });
      expect(s, isNotNull);
      expect(s!.pair(0, 1), VoicePairState.accepted);
      expect(s.pair(1, 0), VoicePairState.declined);
      expect(s.pair(0, 3), VoicePairState.asked);
      expect(s.pair(3, 0), VoicePairState.none, reason: 'not listed');
      expect(s.micOn, <int>{1});
      expect(s.unavailable, <int>{2});
    });

    test('a push missing a list is not a voice_state; bad entries are '
        'skipped one by one', () {
      expect(
        VoiceState.tryParse(<String, Object?>{
          'pairs': <Object?>[],
          'mic_on': <Object?>[],
        }),
        isNull,
      );
      final VoiceState? s = VoiceState.tryParse(<String, Object?>{
        'pairs': <Object?>[
          <String, Object?>{'from': 0, 'to': 0, 'state': 'accepted'},
          <String, Object?>{'from': 0, 'to': 9, 'state': 'accepted'},
          <String, Object?>{'from': 0, 'to': 1, 'state': 'muted'},
          'junk',
          <String, Object?>{'from': 0, 'to': 2, 'state': 'accepted'},
        ],
        'mic_on': <Object?>['x', 5, 3],
        'unavailable': <Object?>[],
      });
      expect(s!.pairs.length, 1);
      expect(s.pair(0, 2), VoicePairState.accepted);
      expect(s.micOn, <int>{3});
    });
  });

  group('the speaker rows', () {
    VoiceState state(Map<(int, int), VoicePairState> pairs, {Set<int>? off}) =>
        VoiceState(pairs: pairs, micOn: const <int>{}, unavailable: off ?? {});

    test('none and asked read as waiting, and so does a mute, which the '
        'server reports as asked', () {
      final VoiceState s = state(<(int, int), VoicePairState>{
        (0, 1): VoicePairState.none,
        (0, 2): VoicePairState.asked,
        (0, 3): VoicePairState.accepted,
      });
      expect(s.rowFor(speaker: 0, listener: 1), VoiceListenerRow.waiting);
      expect(s.rowFor(speaker: 0, listener: 2), VoiceListenerRow.waiting);
      expect(s.rowFor(speaker: 0, listener: 3), VoiceListenerRow.accepted);
    });

    test('declined and unavailable show as they are', () {
      final VoiceState s = state(
        <(int, int), VoicePairState>{(0, 1): VoicePairState.declined},
        off: <int>{2},
      );
      expect(s.rowFor(speaker: 0, listener: 1), VoiceListenerRow.declined);
      expect(s.rowFor(speaker: 0, listener: 2), VoiceListenerRow.unavailable);
    });
  });

  group('voice feedback ids (DESIGN-X250 section 4)', () {
    final String source = File(_mainActivity).readAsStringSync();
    final String timings = _block(source, 'hapticTimings');
    final String amplitudes = _block(source, 'hapticAmplitudes');
    final String sounds = _block(source, 'soundResources');
    final String volumes = _block(source, 'soundVolumes');

    test('the five pattern ids are the wire ids', () {
      expect(FeedbackCue.voiceAsk.id, 'voice_ask');
      expect(FeedbackCue.voiceAccepted.id, 'voice_accepted');
      expect(FeedbackCue.voiceDeclined.id, 'voice_declined');
      expect(FeedbackCue.voiceOn.id, 'voice_on');
      expect(FeedbackCue.voiceOff.id, 'voice_off');
    });

    test('every voice id has a haptic pattern copied from an existing cue, '
        'so no new pattern is introduced', () {
      final Map<String, String> sameAs = <String, String>{
        'voice_ask': 'friend_joined',
        'voice_accepted': 'can_move',
        'voice_declined': 'game_over',
        'voice_on': 'tap',
        'voice_off': 'tap',
      };
      sameAs.forEach((String id, String existing) {
        expect(_entry(timings, id), isNotNull, reason: '$id timings');
        expect(_entry(timings, id), _entry(timings, existing), reason: id);
        expect(_entry(amplitudes, id), isNotNull, reason: '$id amplitudes');
        expect(
          _entry(amplitudes, id),
          _entry(amplitudes, existing),
          reason: id,
        );
      });
    });

    test('the sounds are existing clips; voice_ask reuses the friend-joined '
        'clip, voice_on and voice_off are two tones, voice_declined is '
        'silent', () {
      expect(_entry(sounds, 'voice_ask'), 'R.raw.fb_friend_joined');
      expect(_entry(sounds, 'voice_accepted'), 'R.raw.fb_can_move');
      expect(_entry(sounds, 'voice_on'), 'R.raw.fb_your_turn');
      expect(_entry(sounds, 'voice_off'), 'R.raw.fb_step');
      expect(_entry(sounds, 'voice_on'), isNot(_entry(sounds, 'voice_off')));
      expect(_entry(sounds, 'voice_declined'), isNull);
      for (final String id in <String>[
        'voice_ask',
        'voice_accepted',
        'voice_on',
        'voice_off',
      ]) {
        expect(_entry(volumes, id), isNull, reason: '$id plays at default');
      }
    });
  });
}
