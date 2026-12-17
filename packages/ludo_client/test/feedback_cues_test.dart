// Conformance tests for lib/src/feedback.dart's cuesForFrame, written from
// work/ludo/orders/C-225-feedback.md's cue table (the doctrine's contract,
// section "Deriving cues from the wire") and from docs/PROTOCOL.md section 5
// for the wire fields each frame type carries, against no implementation of
// feedback.dart the author of this file has read. feedback.dart does not
// exist on the branch this file was written on.
//
// Every case asserts the exact cue list, in order, with equals([...]),
// never contains(...): a row of the table that emits the right cues in the
// wrong order, or one extra cue alongside the right ones, is a defect this
// file exists to catch, and contains(...) would let it through.
//
// Frame objects are built with lib/src/net/frame.dart's public const
// constructor only; frame.dart is read, never edited.

import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/net/frame.dart';

/// Any well-shaped id works: cuesForFrame reads only type and data.
const String _id = 'AAAAAAAA';

Frame _frame(String type, Map<String, Object?> data) =>
    Frame(type: type, id: _id, data: data);

/// A seat distinct from [seat], in 0..3, used wherever the table needs a
/// "someone else" seat.
int _otherSeat(int seat) => seat == 0 ? 1 : 0;

void main() {
  // --- the table itself, for mySeat 0 and mySeat 2 --------------------------
  for (final int mySeat in <int>[0, 2]) {
    final int other = _otherSeat(mySeat);

    group('C-225 table, mySeat $mySeat', () {
      test('turn: d.seat == mySeat gives [yourTurn]', () {
        final frame = _frame('turn', <String, Object?>{
          'seat': mySeat,
          'deadline_ms': 45000,
        });
        expect(
          cuesForFrame(frame, mySeat: mySeat),
          equals(<FeedbackCue>[FeedbackCue.yourTurn]),
          reason:
              'a turn frame naming mySeat ($mySeat) must give exactly '
              '[yourTurn]; frame.data=${frame.data}',
        );
      });

      test('rolled: d.seat == mySeat, legal non-empty gives [canMove]', () {
        final frame = _frame('rolled', <String, Object?>{
          'seat': mySeat,
          'value': 4,
          'legal': <int>[0, 2],
          'deadline_ms': 1000,
          'k': 3,
          'reveal': 'a' * 64,
        });
        expect(
          cuesForFrame(frame, mySeat: mySeat),
          equals(<FeedbackCue>[FeedbackCue.canMove]),
          reason:
              'a rolled frame naming mySeat ($mySeat) with a non-empty '
              'legal must give exactly [canMove]; frame.data=${frame.data}',
        );
      });

      test('rolled: d.seat == mySeat, legal empty gives [noMove]', () {
        final frame = _frame('rolled', <String, Object?>{
          'seat': mySeat,
          'value': 6,
          'legal': <int>[],
          'deadline_ms': 1000,
          'k': 4,
          'reveal': 'b' * 64,
        });
        expect(
          cuesForFrame(frame, mySeat: mySeat),
          equals(<FeedbackCue>[FeedbackCue.noMove]),
          reason:
              'a rolled frame naming mySeat ($mySeat) with an empty legal '
              'must give exactly [noMove]; frame.data=${frame.data}',
        );
      });

      test('moved: d.seat == mySeat, no capture, not home gives [] '
          '(C-259 rule 1: the frame plays no step)', () {
        // from 3 to 9: 6 squares.
        final frame = _frame('moved', <String, Object?>{
          'seat': mySeat,
          'token': 1,
          'from': 3,
          'to': 9,
          'captured': <Object?>[],
          'extra_roll': false,
        });
        expect(
          cuesForFrame(frame, mySeat: mySeat),
          equals(const <FeedbackCue>[]),
          reason:
              'C-259 rule 1: a moved frame for mySeat ($mySeat) travelling '
              'from 3 to 9, with no capture and not landing on 57, must '
              'give [], since the frame itself plays no step cue any more '
              '(the board plays it, rule 2); frame.data=${frame.data}',
        );
      });

      test('moved: d.seat != mySeat, some captured entry has seat == mySeat, '
          'gives [capturedMe]', () {
        final frame = _frame('moved', <String, Object?>{
          'seat': other,
          'token': 0,
          'from': 5,
          'to': 10,
          'captured': <Object?>[
            <String, Object?>{'seat': mySeat, 'token': 2},
          ],
          'extra_roll': false,
        });
        expect(
          cuesForFrame(frame, mySeat: mySeat),
          equals(<FeedbackCue>[FeedbackCue.capturedMe]),
          reason:
              'a moved frame by seat $other capturing a token of mySeat '
              '($mySeat) must give exactly [capturedMe]; '
              'frame.data=${frame.data}',
        );
      });

      test('game_over: d.winner == mySeat gives [win]', () {
        final frame = _frame('game_over', <String, Object?>{
          'winner': mySeat,
          'verify_url': 'https://ludo.provefair.app/v/abc123',
        });
        expect(
          cuesForFrame(frame, mySeat: mySeat),
          equals(<FeedbackCue>[FeedbackCue.win]),
          reason:
              'a game_over frame naming mySeat ($mySeat) as winner must '
              'give exactly [win]; frame.data=${frame.data}',
        );
      });

      test(
        'game_over: d.winner != mySeat, mySeat != null, gives [gameOver]',
        () {
          final frame = _frame('game_over', <String, Object?>{
            'winner': other,
            'verify_url': 'https://ludo.provefair.app/v/abc123',
          });
          expect(
            cuesForFrame(frame, mySeat: mySeat),
            equals(<FeedbackCue>[FeedbackCue.gameOver]),
            reason:
                'a game_over frame naming seat $other (not mySeat, '
                '$mySeat) as winner must give exactly [gameOver]; '
                'frame.data=${frame.data}',
          );
        },
      );

      test('a frame type the table does not mention gives [] (the catch-all '
          'row)', () {
        final frame = _frame('room', <String, Object?>{
          'code': 'K7M2QP',
          'seat': mySeat,
        });
        expect(
          cuesForFrame(frame, mySeat: mySeat),
          equals(const <FeedbackCue>[]),
          reason:
              'a "room" frame is not one of the table rows and must '
              'give []; frame.data=${frame.data}',
        );
      });
    });
  }

  // --- moved: step-count boundary cases, docs/RULES.md progress values -----
  group('moved: step count', () {
    test('from -1 to 0 (leaving the yard) gives [] under C-259 rule 1, not '
        'the one step C-225 used to give it', () {
      final frame = _frame('moved', <String, Object?>{
        'seat': 0,
        'token': 0,
        'from': -1,
        'to': 0,
        'captured': <Object?>[],
        'extra_roll': false,
      });
      expect(
        cuesForFrame(frame, mySeat: 0),
        equals(const <FeedbackCue>[]),
        reason:
            'C-259 rule 1: leaving the yard (from -1 to 0), with no '
            'capture and not landing on 57, must give [] -- the frame '
            'itself plays no step cue any more, yard exit included; '
            'frame.data=${frame.data}',
      );
    });

    test('from 10 to 16 gives [] under C-259 rule 1, not the six steps '
        'C-225 used to give it', () {
      final frame = _frame('moved', <String, Object?>{
        'seat': 0,
        'token': 2,
        'from': 10,
        'to': 16,
        'captured': <Object?>[],
        'extra_roll': false,
      });
      expect(
        cuesForFrame(frame, mySeat: 0),
        equals(const <FeedbackCue>[]),
        reason:
            'C-259 rule 1: from 10 to 16, with no capture and not landing '
            'on 57, must give [], regardless of the six squares '
            'travelled; frame.data=${frame.data}',
      );
    });

    test('a plain 6-square move of mine (no capture, not home) gives [], '
        'the new case C-259 asks for', () {
      // from 20 to 26: 6 squares, distinct from the other cases in this
      // file so this case proves the rule on its own evidence.
      final frame = _frame('moved', <String, Object?>{
        'seat': 0,
        'token': 1,
        'from': 20,
        'to': 26,
        'captured': <Object?>[],
        'extra_roll': false,
      });
      expect(
        cuesForFrame(frame, mySeat: 0),
        equals(const <FeedbackCue>[]),
        reason:
            'C-259 rule 1: a plain 6-square move of mine, with no capture '
            'and not landing on 57, must give []; frame.data=${frame.data}',
      );
    });

    test('a capture by me that also lands home gives capturedOther then '
        'home, no step, under C-259 rule 1', () {
      // from 50 to 57: 7 squares, home square, and a capture on the way.
      final frame = _frame('moved', <String, Object?>{
        'seat': 0,
        'token': 3,
        'from': 50,
        'to': 57,
        'captured': <Object?>[
          <String, Object?>{'seat': 1, 'token': 0},
        ],
        'extra_roll': false,
      });
      expect(
        cuesForFrame(frame, mySeat: 0),
        equals(<FeedbackCue>[FeedbackCue.capturedOther, FeedbackCue.home]),
        reason:
            'C-259 rule 1: from 50 to 57 with a non-empty captured and '
            'to == 57 must give capturedOther then home, in that order, '
            'with no step cues at all -- rule 1 drops only the step cues, '
            'what else the frame returns (capturedOther, then home) is '
            'unchanged; frame.data=${frame.data}',
      );
    });
  });

  // --- routine events from another seat produce nothing ---------------------
  group('another seat\'s routine events produce nothing', () {
    test('another seat\'s moved with no capture of mine gives []', () {
      final frame = _frame('moved', <String, Object?>{
        'seat': 1,
        'token': 0,
        'from': 4,
        'to': 8,
        'captured': <Object?>[],
        'extra_roll': false,
      });
      expect(
        cuesForFrame(frame, mySeat: 0),
        equals(const <FeedbackCue>[]),
        reason:
            'a moved frame by seat 1, with mySeat 0 and nothing of mine '
            'captured, must give []; frame.data=${frame.data}',
      );
    });

    test('another seat\'s rolled gives []', () {
      final frame = _frame('rolled', <String, Object?>{
        'seat': 1,
        'value': 5,
        'legal': <int>[0],
        'deadline_ms': 1000,
        'k': 2,
        'reveal': 'c' * 64,
      });
      expect(
        cuesForFrame(frame, mySeat: 0),
        equals(const <FeedbackCue>[]),
        reason:
            'a rolled frame naming seat 1 while mySeat is 0 must give []; '
            'frame.data=${frame.data}',
      );
    });

    test('another seat\'s turn gives []', () {
      final frame = _frame('turn', <String, Object?>{
        'seat': 1,
        'deadline_ms': 45000,
      });
      expect(
        cuesForFrame(frame, mySeat: 0),
        equals(const <FeedbackCue>[]),
        reason:
            'a turn frame naming seat 1 while mySeat is 0 must give []; '
            'frame.data=${frame.data}',
      );
    });
  });

  // --- multiple tokens of mine captured in one move --------------------------
  group('another seat captures two of my tokens in one move', () {
    test('gives exactly one capturedMe, not two', () {
      final frame = _frame('moved', <String, Object?>{
        'seat': 1,
        'token': 3,
        'from': 20,
        'to': 26,
        'captured': <Object?>[
          <String, Object?>{'seat': 0, 'token': 0},
          <String, Object?>{'seat': 0, 'token': 1},
        ],
        'extra_roll': false,
      });
      expect(
        cuesForFrame(frame, mySeat: 0),
        equals(<FeedbackCue>[FeedbackCue.capturedMe]),
        reason:
            'two of mySeat\'s (0) tokens captured by seat 1 in one move '
            'must still give exactly one capturedMe, however many of '
            'mine were hit; frame.data=${frame.data}',
      );
    });
  });

  // --- mySeat == null: every frame type gives [] -----------------------------
  group('mySeat == null gives [] for every frame type but a capture', () {
    final cases = <String, Frame>{
      'turn': _frame('turn', <String, Object?>{
        'seat': 0,
        'deadline_ms': 45000,
      }),
      'rolled (canMove-shaped)': _frame('rolled', <String, Object?>{
        'seat': 0,
        'value': 4,
        'legal': <int>[0],
        'deadline_ms': 1000,
        'k': 1,
        'reveal': 'a' * 64,
      }),
      'rolled (noMove-shaped)': _frame('rolled', <String, Object?>{
        'seat': 0,
        'value': 6,
        'legal': <int>[],
        'deadline_ms': 1000,
        'k': 1,
        'reveal': 'a' * 64,
      }),
      'moved (plain)': _frame('moved', <String, Object?>{
        'seat': 0,
        'token': 0,
        'from': 0,
        'to': 5,
        'captured': <Object?>[],
        'extra_roll': false,
      }),
      'game_over (winner 0)': _frame('game_over', <String, Object?>{
        'winner': 0,
        'verify_url': 'https://ludo.provefair.app/v/abc123',
      }),
      'game_over (winner 1)': _frame('game_over', <String, Object?>{
        'winner': 1,
        'verify_url': 'https://ludo.provefair.app/v/abc123',
      }),
    };

    for (final entry in cases.entries) {
      test('${entry.key} gives [] when mySeat is null', () {
        expect(
          cuesForFrame(entry.value, mySeat: null),
          equals(const <FeedbackCue>[]),
          reason:
              'mySeat == null must give [] regardless of frame type or '
              'shape; case "${entry.key}", frame.data=${entry.value.data}',
        );
      });
    }

    // C-588 D2: the one case a null seat no longer answers [] for. It was a
    // member of the map above (seat 1 capturing a seat-0 token, answered []
    // for a spectator); a spectator now hears any capture between seats.
    test('moved (captures a seat-0 token) gives [captureSeen] when mySeat is '
        'null (C-588 D2)', () {
      final frame = _frame('moved', <String, Object?>{
        'seat': 1,
        'token': 0,
        'from': 5,
        'to': 10,
        'captured': <Object?>[
          <String, Object?>{'seat': 0, 'token': 1},
        ],
        'extra_roll': false,
      });
      expect(
        cuesForFrame(frame, mySeat: null),
        equals(<FeedbackCue>[FeedbackCue.values.byName('captureSeen')]),
        reason:
            'C-588 D2: a spectator (mySeat null) hears a capture between '
            'seats as [captureSeen]; frame.data=${frame.data}',
      );
    });
  });

  // --- malformed frames: [] and never a thrown exception ---------------------
  group('malformed frames give [] and do not throw', () {
    void expectEmptyAndNoThrow(String label, Frame frame, int? mySeat) {
      test('$label gives [] and does not throw', () {
        List<FeedbackCue>? cues;
        expect(
          () => cues = cuesForFrame(frame, mySeat: mySeat),
          returnsNormally,
          reason:
              'cuesForFrame must never throw on a malformed frame ($label); '
              'frame.type=${frame.type}, frame.data=${frame.data}',
        );
        expect(
          cues,
          equals(const <FeedbackCue>[]),
          reason:
              'a malformed frame ($label) must give [], got $cues; '
              'frame.type=${frame.type}, frame.data=${frame.data}',
        );
      });
    }

    expectEmptyAndNoThrow(
      'turn with seat missing entirely',
      _frame('turn', <String, Object?>{'deadline_ms': 45000}),
      0,
    );

    expectEmptyAndNoThrow(
      'rolled with legal not a list (a String)',
      _frame('rolled', <String, Object?>{
        'seat': 0,
        'value': 3,
        'legal': 'not-a-list',
        'deadline_ms': 500,
        'k': 1,
        'reveal': 'a' * 64,
      }),
      0,
    );

    expectEmptyAndNoThrow(
      'moved with to as a String',
      _frame('moved', <String, Object?>{
        'seat': 0,
        'token': 0,
        'from': 5,
        'to': 'nine',
        'captured': <Object?>[],
        'extra_roll': false,
      }),
      0,
    );

    expectEmptyAndNoThrow(
      'an unknown frame type',
      _frame('confetti_burst', <String, Object?>{'seat': 0}),
      0,
    );

    expectEmptyAndNoThrow(
      'turn_passed (the noMove already came with the rolled that caused '
      'it)',
      _frame('turn_passed', <String, Object?>{
        'seat': 0,
        'reason': 'no_legal_move',
      }),
      0,
    );

    // Bonus malformed cases, past the five the order names by name, still
    // squarely inside the table's own catch-all row ("a field missing or
    // of the wrong type" gives []).
    expectEmptyAndNoThrow(
      'rolled with seat as a String, not an int',
      _frame('rolled', <String, Object?>{
        'seat': '0',
        'value': 3,
        'legal': <int>[0],
        'deadline_ms': 500,
        'k': 1,
        'reveal': 'a' * 64,
      }),
      0,
    );

    expectEmptyAndNoThrow(
      'game_over with winner missing entirely',
      _frame('game_over', <String, Object?>{
        'verify_url': 'https://ludo.provefair.app/v/abc123',
      }),
      0,
    );

    expectEmptyAndNoThrow(
      'moved with captured not a list (a String)',
      _frame('moved', <String, Object?>{
        'seat': 0,
        'token': 0,
        'from': 0,
        'to': 5,
        'captured': 'oops',
        'extra_roll': false,
      }),
      0,
    );

    expectEmptyAndNoThrow(
      'moved with from as a String',
      _frame('moved', <String, Object?>{
        'seat': 0,
        'token': 0,
        'from': 'zero',
        'to': 5,
        'captured': <Object?>[],
        'extra_roll': false,
      }),
      0,
    );
  });

  // --- every enum value's id is the wire string C-225 names -----------------
  group('FeedbackCue.id matches the wire string for every value', () {
    const expectedIds = <FeedbackCue, String>{
      FeedbackCue.yourTurn: 'your_turn',
      FeedbackCue.canMove: 'can_move',
      FeedbackCue.noMove: 'no_move',
      FeedbackCue.step: 'step',
      FeedbackCue.capturedOther: 'captured_other',
      FeedbackCue.capturedMe: 'captured_me',
      FeedbackCue.home: 'home',
      FeedbackCue.win: 'win',
      FeedbackCue.gameOver: 'game_over',
      FeedbackCue.invalidTap: 'invalid_tap',
      FeedbackCue.tap: 'tap',
    };

    // C-468 D6 appends these after tap, in this order (order 469). Looked
    // up by name so the cases above still compile and run on a tree where
    // the two cues do not exist yet.
    Map<FeedbackCue, String> allExpectedIds() => <FeedbackCue, String>{
      ...expectedIds,
      FeedbackCue.values.byName('dieLand'): 'die_land',
      FeedbackCue.values.byName('gloat'): 'gloat',
      FeedbackCue.values.byName('captureSeen'): 'capture_seen',
      FeedbackCue.values.byName('friendJoined'): 'friend_joined',
      FeedbackCue.values.byName('voiceAsk'): 'voice_ask',
      FeedbackCue.values.byName('voiceAccepted'): 'voice_accepted',
      FeedbackCue.values.byName('voiceDeclined'): 'voice_declined',
      FeedbackCue.values.byName('voiceOn'): 'voice_on',
      FeedbackCue.values.byName('voiceOff'): 'voice_off',
      FeedbackCue.values.byName('enter'): 'enter',
      FeedbackCue.values.byName('six'): 'six',
      FeedbackCue.values.byName('timerLow'): 'timer_low',
      FeedbackCue.values.byName('knock'): 'knock',
      FeedbackCue.values.byName('startAsked'): 'start_asked',
      FeedbackCue.values.byName('chatRefused'): 'chat_refused',
    };

    test('there are exactly twenty-six values, matching C-225, C-422 D1, '
        'C-468 D6, C-588 D1, C-599 D1, X250, X-A11Y-1 and order 777', () {
      expect(
        FeedbackCue.values,
        hasLength(26),
        reason:
            'C-225 defines ten FeedbackCue values, C-422 D1 appends tap, '
            'C-468 D6 appends dieLand and gloat after it, C-588 D1 appends '
            'captureSeen after gloat, C-599 D1 appends friendJoined '
            'after captureSeen, X250 appends the five voice cues and '
            'X-A11Y-1 appends enter, six and timerLow, order 777 appends '
            'knock, startAsked and chatRefused; got '
            '${FeedbackCue.values.length}: ${FeedbackCue.values}',
      );
      expect(
        FeedbackCue.values.skip(11).take(15).toList(),
        equals(<FeedbackCue>[
          FeedbackCue.values.byName('dieLand'),
          FeedbackCue.values.byName('gloat'),
          FeedbackCue.values.byName('captureSeen'),
          FeedbackCue.values.byName('friendJoined'),
          FeedbackCue.values.byName('voiceAsk'),
          FeedbackCue.values.byName('voiceAccepted'),
          FeedbackCue.values.byName('voiceDeclined'),
          FeedbackCue.values.byName('voiceOn'),
          FeedbackCue.values.byName('voiceOff'),
          FeedbackCue.values.byName('enter'),
          FeedbackCue.values.byName('six'),
          FeedbackCue.values.byName('timerLow'),
          FeedbackCue.values.byName('knock'),
          FeedbackCue.values.byName('startAsked'),
          FeedbackCue.values.byName('chatRefused'),
        ]),
        reason:
            'C-468 D6, C-588 D1, C-599 D1, X250, X-A11Y-1: dieLand, gloat, '
            'captureSeen, friendJoined, the voice cues, enter, six, timerLow, knock, startAsked and chatRefused come in that '
            'order after tap; got ${FeedbackCue.values}',
      );
    });

    for (final entry in expectedIds.entries) {
      test('${entry.key}.id == "${entry.value}"', () {
        expect(
          entry.key.id,
          entry.value,
          reason:
              'FeedbackCue.${entry.key}.id must equal the wire string '
              '"${entry.value}" C-225 names for it; got "${entry.key.id}"',
        );
      });
    }

    test('every FeedbackCue value is covered by the map above', () {
      expect(
        allExpectedIds().keys.toSet(),
        equals(FeedbackCue.values.toSet()),
        reason:
            'the expected ids must cover every FeedbackCue.values entry, or '
            'this test silently stops proving anything about a new cue; '
            'missing from expectedIds: '
            '${FeedbackCue.values.toSet().difference(allExpectedIds().keys.toSet())}',
      );
    });

    // Declared at group level: a test() inside a running test body throws
    // (order 469 RETURN 1).
    test('the two C-468 cues carry the wire ids die_land and gloat', () {
      for (final MapEntry<FeedbackCue, String> entry
          in <MapEntry<FeedbackCue, String>>[
            MapEntry<FeedbackCue, String>(
              FeedbackCue.values.byName('dieLand'),
              'die_land',
            ),
            MapEntry<FeedbackCue, String>(
              FeedbackCue.values.byName('gloat'),
              'gloat',
            ),
          ]) {
        expect(
          entry.key.id,
          entry.value,
          reason: 'FeedbackCue.${entry.key.name}.id must be "${entry.value}"',
        );
      }
    });
  });

  // --- C-588 D1: the wire id of the new cue --------------------------------
  group('FeedbackCue.captureSeen (C-588 D1)', () {
    test('carries the wire id capture_seen', () {
      expect(
        FeedbackCue.values.byName('captureSeen').id,
        'capture_seen',
        reason: 'C-588 D1: captureSeen.id must be "capture_seen"',
      );
    });
  });

  // --- C-599 D1: the wire id of the new cue --------------------------------
  group('FeedbackCue.friendJoined (C-599 D1)', () {
    test('carries the wire id friend_joined', () {
      expect(
        FeedbackCue.values.byName('friendJoined').id,
        'friend_joined',
        reason: 'C-599 D1: friendJoined.id must be "friend_joined"',
      );
    });

    test('sits right after captureSeen, the last of the old values', () {
      final List<FeedbackCue> all = FeedbackCue.values;
      final int at = all.indexOf(FeedbackCue.values.byName('captureSeen'));
      expect(at, greaterThanOrEqualTo(0), reason: 'captureSeen must exist');
      expect(
        all.length > at + 1 ? all[at + 1].name : null,
        'friendJoined',
        reason:
            'C-599 D1: friendJoined is appended right after captureSeen; '
            'values are ${all.map((FeedbackCue c) => c.name).toList()}',
      );
    });

    test('every older cue keeps its index and its wire id', () {
      const List<String> older = <String>[
        'your_turn',
        'can_move',
        'no_move',
        'step',
        'captured_other',
        'captured_me',
        'home',
        'win',
        'game_over',
        'invalid_tap',
        'tap',
        'die_land',
        'gloat',
        'capture_seen',
      ];
      expect(
        FeedbackCue.values.take(older.length).map((FeedbackCue c) => c.id),
        orderedEquals(older),
        reason:
            'C-599 D1 only appends; the first ${older.length} ids and their '
            'order must be unchanged; got '
            '${FeedbackCue.values.map((FeedbackCue c) => c.id).toList()}',
      );
    });
  });

  // --- C-599 D3: when the cue comes from a frame ---------------------------
  group('cuesForFrame: player_joined (C-599 D3)', () {
    List<FeedbackCue> friend() => <FeedbackCue>[
      FeedbackCue.values.byName('friendJoined'),
    ];

    for (final int mySeat in <int>[0, 1, 2, 3]) {
      for (final int joined in <int>[0, 1, 2, 3]) {
        if (joined == mySeat) {
          test('mySeat $mySeat, player_joined naming my own seat: []', () {
            final Frame frame = _frame('player_joined', <String, Object?>{
              'seat': joined,
              'name': 'Karim',
            });
            expect(
              cuesForFrame(frame, mySeat: mySeat),
              equals(const <FeedbackCue>[]),
              reason:
                  'C-599 D3: a player_joined naming my own seat ($mySeat) '
                  'gives []; frame.data=${frame.data}',
            );
          });
        } else {
          test('mySeat $mySeat, player_joined naming seat $joined: '
              '[friendJoined]', () {
            final Frame frame = _frame('player_joined', <String, Object?>{
              'seat': joined,
              'name': 'Karim',
            });
            expect(
              cuesForFrame(frame, mySeat: mySeat),
              equals(friend()),
              reason:
                  'C-599 D3: a player_joined naming another seat ($joined) '
                  'for mySeat $mySeat gives exactly [friendJoined]; '
                  'frame.data=${frame.data}',
            );
          });
        }
      }
    }

    for (final int joined in <int>[0, 1, 2, 3]) {
      test('mySeat null, player_joined naming seat $joined: []', () {
        final Frame frame = _frame('player_joined', <String, Object?>{
          'seat': joined,
          'name': 'Karim',
        });
        expect(
          cuesForFrame(frame, mySeat: null),
          equals(const <FeedbackCue>[]),
          reason:
              'C-599 D3: a null mySeat (a spectator, a seat not yet '
              'assigned) gets no friend cue; frame.data=${frame.data}',
        );
      });
    }

    final Map<String, Map<String, Object?>> malformed =
        <String, Map<String, Object?>>{
          'seat missing': <String, Object?>{'name': 'Karim'},
          'seat null': <String, Object?>{'seat': null, 'name': 'Karim'},
          'seat a string': <String, Object?>{'seat': '1', 'name': 'Karim'},
          'seat a double': <String, Object?>{'seat': 1.0, 'name': 'Karim'},
          'seat a bool': <String, Object?>{'seat': true, 'name': 'Karim'},
          'seat a list': <String, Object?>{
            'seat': <int>[1],
            'name': 'Karim',
          },
          'empty data': <String, Object?>{},
        };
    for (final MapEntry<String, Map<String, Object?>> entry
        in malformed.entries) {
      test('player_joined with ${entry.key}: [] and no throw', () {
        final Frame frame = _frame('player_joined', entry.value);
        for (final int? mySeat in <int?>[null, 0, 2]) {
          late List<FeedbackCue> cues;
          expect(
            () => cues = cuesForFrame(frame, mySeat: mySeat),
            returnsNormally,
            reason:
                'C-599 D3: ${entry.key} must answer [], never throw; '
                'mySeat $mySeat, frame.data=${frame.data}',
          );
          expect(
            cues,
            equals(const <FeedbackCue>[]),
            reason:
                'C-599 D3: ${entry.key} gives []; mySeat $mySeat, '
                'frame.data=${frame.data}, got $cues',
          );
        }
      });
    }

    test('the name does not matter: a missing name still names a seat', () {
      final Frame frame = _frame('player_joined', <String, Object?>{'seat': 3});
      expect(
        cuesForFrame(frame, mySeat: 1),
        equals(friend()),
        reason:
            'C-599 D3 reads only seat; a frame carrying a seat and no name '
            'still answers [friendJoined]; frame.data=${frame.data}',
      );
    });
  });

  // --- C-599 D6: no other frame type gained a cue --------------------------
  group('cuesForFrame: frames that must stay silent (C-599 D6)', () {
    // player_left and presence name a seat the same way player_joined
    // does; X132 is not tonight, so they answer [] for every viewer.
    final List<Frame> quiet = <Frame>[
      _frame('player_left', <String, Object?>{'seat': 2, 'host_seat': 0}),
      _frame('player_left', <String, Object?>{'seat': 1, 'host_seat': 0}),
      _frame('presence', <String, Object?>{'seat': 2, 'connected': true}),
      _frame('presence', <String, Object?>{'seat': 2, 'connected': false}),
      _frame('seat_assigned', <String, Object?>{'seat': 2, 'seat_token': 't'}),
      _frame('room', <String, Object?>{'seat': 2, 'code': 'ABC234'}),
      _frame('game_started', <String, Object?>{'seat': 2}),
      _frame('turn_passed', <String, Object?>{'seat': 2}),
      _frame('seat_seed', <String, Object?>{'seat': 2}),
      _frame('emote', <String, Object?>{'seat': 2}),
      _frame('player_joined_late', <String, Object?>{'seat': 2}),
      _frame('Player_Joined', <String, Object?>{'seat': 2}),
    ];
    for (final Frame frame in quiet) {
      for (final int? mySeat in <int?>[null, 0, 1, 2, 3]) {
        test('${frame.type} ${frame.data} for mySeat $mySeat: []', () {
          expect(
            cuesForFrame(frame, mySeat: mySeat),
            equals(const <FeedbackCue>[]),
            reason:
                'C-599 D3/D6: only the exact type player_joined gains a '
                'cue; ${frame.type} ${frame.data} for mySeat $mySeat '
                'must stay []',
          );
        });
      }
    }

    test('the old battery never yields friendJoined', () {
      final List<Frame> frames = <Frame>[
        for (final int seat in <int>[0, 1, 2, 3]) ...<Frame>[
          _frame('turn', <String, Object?>{'seat': seat, 'deadline_ms': 1}),
          _frame('rolled', <String, Object?>{
            'seat': seat,
            'value': 6,
            'legal': <int>[0],
            'deadline_ms': 1000,
            'k': 2,
            'reveal': 'c' * 64,
          }),
          _frame('moved', <String, Object?>{
            'seat': seat,
            'token': 0,
            'from': 5,
            'to': 10,
            'captured': <Object?>[
              <String, Object?>{'seat': (seat + 1) % 4, 'token': 1},
            ],
            'extra_roll': false,
          }),
          _frame('game_over', <String, Object?>{
            'winner': seat,
            'verify_url': 'https://ludo.provefair.app/v/abc123',
          }),
        ],
      ];
      for (final int? mySeat in <int?>[null, 0, 1, 2, 3]) {
        for (final Frame frame in frames) {
          final List<FeedbackCue> cues = cuesForFrame(frame, mySeat: mySeat);
          expect(
            cues.map((FeedbackCue c) => c.id),
            isNot(contains('friend_joined')),
            reason:
                'C-599 D3: ${frame.type} ${frame.data} for mySeat $mySeat '
                'gave $cues; nothing but player_joined may produce '
                'friendJoined',
          );
        }
      }
    });
  });

  // --- C-468 D6: cuesForFrame is unchanged, neither new cue comes from a
  // frame (order 469) -------------------------------------------------------
  group('cuesForFrame never derives dieLand or gloat from a frame', () {
    final List<Frame> frames = <Frame>[
      for (final int seat in <int>[0, 1, 2, 3]) ...<Frame>[
        _frame('turn', <String, Object?>{'seat': seat, 'deadline_ms': 45000}),
        for (final List<int> legal in <List<int>>[
          <int>[],
          <int>[0],
          <int>[0, 3],
        ])
          _frame('rolled', <String, Object?>{
            'seat': seat,
            'value': 6,
            'legal': legal,
            'deadline_ms': 1000,
            'k': 2,
            'reveal': 'c' * 64,
          }),
        _frame('moved', <String, Object?>{
          'seat': seat,
          'token': 0,
          'from': 5,
          'to': 10,
          'captured': <Object?>[
            <String, Object?>{'seat': (seat + 1) % 4, 'token': 1},
            <String, Object?>{'seat': (seat + 2) % 4, 'token': 0},
          ],
          'extra_roll': true,
        }),
        _frame('moved', <String, Object?>{
          'seat': seat,
          'token': 0,
          'from': 52,
          'to': 57,
          'captured': <Object?>[],
          'extra_roll': false,
        }),
        _frame('game_over', <String, Object?>{
          'winner': seat,
          'verify_url': 'https://ludo.provefair.app/v/abc123',
        }),
      ],
    ];

    for (final int mySeat in <int>[0, 1, 2, 3]) {
      test('mySeat $mySeat: no frame in the battery yields dieLand or '
          'gloat', () {
        for (final Frame frame in frames) {
          final List<FeedbackCue> cues = cuesForFrame(frame, mySeat: mySeat);
          expect(
            cues.contains(FeedbackCue.values.byName('dieLand')) ||
                cues.contains(FeedbackCue.values.byName('gloat')) ||
                cues.contains(FeedbackCue.enter) ||
                cues.contains(FeedbackCue.six) ||
                cues.contains(FeedbackCue.timerLow),
            isFalse,
            reason:
                'C-468 D6 / X-A11Y-1: cuesForFrame never emits screen-driven '
                'cues; ${frame.type} ${frame.data} for mySeat $mySeat gave '
                '$cues',
          );
        }
      });
    }
  });

  group('X-A11Y-1 cues: enter, six and timerLow wire ids', () {
    test('wire ids are enter, six and timer_low', () {
      expect(FeedbackCue.enter.id, 'enter');
      expect(FeedbackCue.six.id, 'six');
      expect(FeedbackCue.timerLow.id, 'timer_low');
    });

    test('no two FeedbackCue values share a wire id', () {
      final List<String> ids = FeedbackCue.values
          .map((FeedbackCue c) => c.id)
          .toList();
      expect(
        ids.toSet().length,
        ids.length,
        reason: 'every FeedbackCue must have a unique wire id; got $ids',
      );
    });
  });
}
