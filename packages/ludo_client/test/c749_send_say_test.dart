// Net proof for order 749 (X249): RoomConnection.say, RoomController.sendSay
// and the rule that a `say` frame never enters the game transcript. Written
// from work/ludo/orders/749-x249-typed-chat-client.md and docs/PROTOCOL.md
// section 42 alone; the implementation has not been read.
//
// Same rig as emote_net_test.dart: a real RoomController over FakeTransport,
// every reply a decoded wire frame, the server's answer injected with `re`
// set to the request's `id`. Nothing sleeps; time is the pump's.
//
// The file does not compile on a tree without lib/src/typed_chat.dart,
// RoomConnection.say and RoomController.sendSay.
//
// Symbols assumed beyond the fixed interfaces: none. SayOutcome is read by
// kind, retryMs, state and until only.
//
// Ambiguities, reported and not invented around:
//   - A RATE_LIMITED with no usable retry_ms: only the kind is asserted.
//   - A `d.state` this client does not know: only "no throw, kind blocked" is
//     asserted.

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/net/connection.dart';
import 'package:ludo_client/src/net/frame.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/typed_chat.dart';

import 'net/fake_transport.dart';
import 'support/c468_harness.dart';
import 'support/c749_harness.dart';
import 'support/roll_tray_harness.dart';

Future<RollTrayDrive> _open(
  WidgetTester tester, {
  List<Duration> delays = const <Duration>[],
}) => connectPlaying(
  tester,
  turn: awaitRollTurn(0),
  seats: pairSeats(mySeat: 0),
  autoReconnectDelays: delays,
);

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

class _Slot {
  _Slot(Future<SayOutcome> future) {
    future.then(
      (SayOutcome v) {
        value = v;
      },
      onError: (Object e) {
        error = e;
      },
    );
  }

  SayOutcome? value;
  Object? error;
}

const int _untilMs = 1900000000000;

void main() {
  // ---------------------------------------------------------------
  // The request and the admitted answer.
  // ---------------------------------------------------------------
  testWidgets('sendSay sends one say frame {"text": collapsed} and is '
      'admitted on the server copy', (tester) async {
    final RollTrayDrive d = await _open(tester);
    try {
      final int from = d.transport.sentRaw.length;
      final _Slot slot = _Slot(d.controller.sendSay('  good   luck  '));
      await _settle(tester);
      final List<Map<String, Object?>> sent = saysSince(d.transport, from);
      expect(sent, hasLength(1), reason: 'one say frame, got $sent');
      expect(sent.single['v'], 1);
      expect(sent.single['t'], 'say');
      expect(
        sent.single['d'],
        <String, Object?>{'text': 'good luck'},
        reason: 'd is exactly {"text": "good luck"}: normalised, no other key',
      );
      expect(sent.single['id'], isA<String>());
      expect(sent.single.containsKey('re'), isFalse);
      expect(slot.value, isNull, reason: 'waits for the copy');
      await pushRaw(
        tester,
        d,
        sayFrame(seat: 0, text: 'good luck', re: sent.single['id']! as String),
      );
      expect(slot.value, isNotNull);
      expect(slot.value!.kind, SayKind.admitted);
      expect(slot.value!.retryMs, isNull);
      expect(d.controller.phase, RoomPhase.connected);
      expect(sentTypesSince(d.transport, from), <String>['say']);
    } finally {
      await releaseGame(tester, d);
    }
  });

  testWidgets('the future waits for its own copy: another seat, a stale re '
      'and an unrelated error do not settle it', (tester) async {
    final RollTrayDrive d = await _open(tester);
    try {
      final int from = d.transport.sentRaw.length;
      final _Slot slot = _Slot(d.controller.sendSay('hello'));
      await _settle(tester);
      final String id = theSayId(d.transport, from, 'wait');
      await pushRaw(tester, d, sayFrame(seat: 1, text: 'hello'));
      expect(slot.value, isNull, reason: 'another seat\'s say, no re');
      await pushRaw(
        tester,
        d,
        sayFrame(seat: 0, text: 'hello', re: 'some-other-id'),
      );
      expect(slot.value, isNull, reason: 'a copy answering another id');
      await pushRaw(
        tester,
        d,
        errorWith(re: 'some-other-id', code: 'CHAT_UNAVAILABLE'),
      );
      expect(slot.value, isNull, reason: 'an error for another id');
      await pushRaw(tester, d, sayFrame(seat: 0, text: 'hello', re: id));
      expect(slot.value?.kind, SayKind.admitted);
    } finally {
      await releaseGame(tester, d);
    }
  });

  testWidgets('a copy replayed after the future settled changes nothing', (
    tester,
  ) async {
    final RollTrayDrive d = await _open(tester);
    try {
      final int from = d.transport.sentRaw.length;
      final _Slot slot = _Slot(d.controller.sendSay('once'));
      await _settle(tester);
      final String id = theSayId(d.transport, from, 'replay');
      final String copy = sayFrame(seat: 0, text: 'once', re: id);
      await pushRaw(tester, d, copy);
      await pushRaw(tester, d, copy);
      expect(slot.value?.kind, SayKind.admitted);
      expect(slot.error, isNull);
      expect(d.controller.phase, RoomPhase.connected);
      expect(sentTypesSince(d.transport, from), <String>[
        'say',
      ], reason: 'a replayed copy starts no resume');
    } finally {
      await releaseGame(tester, d);
    }
  });

  testWidgets('two sends in flight are each settled by their own reply', (
    tester,
  ) async {
    final RollTrayDrive d = await _open(tester);
    try {
      final int from = d.transport.sentRaw.length;
      final _Slot first = _Slot(d.controller.sendSay('one'));
      final _Slot second = _Slot(d.controller.sendSay('two'));
      await _settle(tester);
      final List<Map<String, Object?>> sent = saysSince(d.transport, from);
      expect(sent, hasLength(2), reason: 'both went out: $sent');
      await pushRaw(
        tester,
        d,
        sayFrame(seat: 0, text: 'two', re: sent[1]['id']! as String),
      );
      expect(second.value?.kind, SayKind.admitted);
      expect(first.value, isNull);
      await pushRaw(
        tester,
        d,
        errorWith(
          re: sent[0]['id']! as String,
          code: 'RATE_LIMITED',
          extra: <String, Object?>{'retry_ms': 777},
        ),
      );
      expect(first.value?.kind, SayKind.rateLimited);
      expect(first.value?.retryMs, 777);
    } finally {
      await releaseGame(tester, d);
    }
  });

  // ---------------------------------------------------------------
  // Null text never sends.
  // ---------------------------------------------------------------
  final Map<String, String> unsendable = <String, String>{
    'empty': '',
    'spaces': '     ',
    '81 code points': 'a' * 81,
    '81 emoji': '\u{1F600}' * 81,
    'newline inside': 'a\nb',
    'NUL': 'a\u0000b',
    'DEL': 'a\u007Fb',
    'C1 control': 'a\u0090b',
    'right-to-left override': '${cp(0x202E)}abc',
    'isolate': 'a${cp(0x2067)}b',
    'zero width space': 'a${cp(0x200B)}b',
    'byte order mark': '${cp(0xFEFF)}abc',
    'word joiner': 'a${cp(0x2060)}b',
  };
  for (final MapEntry<String, String> e in unsendable.entries) {
    testWidgets('sendSay(${e.key}) is failed and sends nothing', (
      tester,
    ) async {
      final RollTrayDrive d = await _open(tester);
      try {
        final int from = d.transport.sentRaw.length;
        final _Slot slot = _Slot(d.controller.sendSay(e.value));
        await _settle(tester);
        expect(
          slot.value?.kind,
          SayKind.failed,
          reason: '${e.key}: expected failed, got ${slot.value?.kind}',
        );
        expect(slot.error, isNull);
        expect(
          d.transport.sentRaw.length,
          from,
          reason:
              '${e.key}: nothing may go on the wire, sent '
              '${sentTypesSince(d.transport, from)}',
        );
        expect(d.controller.phase, RoomPhase.connected);
        expect(d.controller.errorCode, isNull);
      } finally {
        await releaseGame(tester, d);
      }
    });
  }

  testWidgets('exactly 80 code points is sent, 81 is not, in one controller', (
    tester,
  ) async {
    final RollTrayDrive d = await _open(tester);
    try {
      int from = d.transport.sentRaw.length;
      unawaited(d.controller.sendSay('a' * 81));
      await _settle(tester);
      expect(saysSince(d.transport, from), isEmpty, reason: '81 never sent');
      from = d.transport.sentRaw.length;
      unawaited(d.controller.sendSay('\u{1F600}' * 80));
      await _settle(tester);
      final List<Map<String, Object?>> sent = saysSince(d.transport, from);
      expect(sent, hasLength(1), reason: '80 emoji are sent: $sent');
      expect(
        (sent.single['d']! as Map<String, Object?>)['text'],
        '\u{1F600}' * 80,
      );
    } finally {
      await releaseGame(tester, d);
    }
  });

  // ---------------------------------------------------------------
  // The server's codes.
  // ---------------------------------------------------------------
  Future<SayOutcome> answer(
    WidgetTester tester,
    RollTrayDrive d,
    String code, {
    Map<String, Object?> extra = const <String, Object?>{},
  }) async {
    final int from = d.transport.sentRaw.length;
    final _Slot slot = _Slot(d.controller.sendSay('hello there'));
    await _settle(tester);
    final String id = theSayId(d.transport, from, code);
    await pushRaw(tester, d, errorWith(re: id, code: code, extra: extra));
    expect(slot.error, isNull, reason: '$code: must not throw');
    expect(slot.value, isNotNull, reason: '$code: must settle');
    return slot.value!;
  }

  testWidgets('RATE_LIMITED carries retry_ms', (tester) async {
    final RollTrayDrive d = await _open(tester);
    try {
      final SayOutcome o = await answer(
        tester,
        d,
        'RATE_LIMITED',
        extra: <String, Object?>{'retry_ms': 41234},
      );
      expect(o.kind, SayKind.rateLimited);
      expect(o.retryMs, 41234);
    } finally {
      await releaseGame(tester, d);
    }
  });

  testWidgets('RATE_LIMITED retry_ms 1 (the 59 999 ms case) is read as 1', (
    tester,
  ) async {
    final RollTrayDrive d = await _open(tester);
    try {
      final SayOutcome o = await answer(
        tester,
        d,
        'RATE_LIMITED',
        extra: <String, Object?>{'retry_ms': 1},
      );
      expect(o.kind, SayKind.rateLimited);
      expect(o.retryMs, 1);
    } finally {
      await releaseGame(tester, d);
    }
  });

  for (final Object? bad in <Object?>[
    'soon',
    null,
    1.5,
    <int>[3],
  ]) {
    testWidgets('RATE_LIMITED with an unusable retry_ms ($bad) is still '
        'rateLimited and does not throw', (tester) async {
      final RollTrayDrive d = await _open(tester);
      try {
        final SayOutcome o = await answer(
          tester,
          d,
          'RATE_LIMITED',
          extra: <String, Object?>{'retry_ms': bad},
        );
        expect(o.kind, SayKind.rateLimited);
      } finally {
        await releaseGame(tester, d);
      }
    });
  }

  testWidgets('RATE_LIMITED with no d.retry_ms at all is rateLimited', (
    tester,
  ) async {
    final RollTrayDrive d = await _open(tester);
    try {
      final SayOutcome o = await answer(tester, d, 'RATE_LIMITED');
      expect(o.kind, SayKind.rateLimited);
    } finally {
      await releaseGame(tester, d);
    }
  });

  testWidgets('CHAT_BLOCKED warned: blocked, state warned, no until', (
    tester,
  ) async {
    final RollTrayDrive d = await _open(tester);
    try {
      final SayOutcome o = await answer(
        tester,
        d,
        'CHAT_BLOCKED',
        extra: <String, Object?>{'state': 'warned', 'until': null},
      );
      expect(o.kind, SayKind.blocked);
      expect(o.state, 'warned');
      expect(o.until, isNull);
      expect(o.retryMs, isNull);
    } finally {
      await releaseGame(tester, d);
    }
  });

  testWidgets('CHAT_BLOCKED muted: blocked, state muted, until from epoch ms', (
    tester,
  ) async {
    final RollTrayDrive d = await _open(tester);
    try {
      final SayOutcome o = await answer(
        tester,
        d,
        'CHAT_BLOCKED',
        extra: <String, Object?>{'state': 'muted', 'until': _untilMs},
      );
      expect(o.kind, SayKind.blocked);
      expect(o.state, 'muted');
      expect(o.until, isNotNull);
      expect(o.until!.millisecondsSinceEpoch, _untilMs);
    } finally {
      await releaseGame(tester, d);
    }
  });

  testWidgets('CHAT_BLOCKED off: blocked, state off, no until', (tester) async {
    final RollTrayDrive d = await _open(tester);
    try {
      final SayOutcome o = await answer(
        tester,
        d,
        'CHAT_BLOCKED',
        extra: <String, Object?>{'state': 'off', 'until': null},
      );
      expect(o.kind, SayKind.blocked);
      expect(o.state, 'off');
      expect(o.until, isNull);
    } finally {
      await releaseGame(tester, d);
    }
  });

  testWidgets('CHAT_MUTED muted: muted, until from epoch ms', (tester) async {
    final RollTrayDrive d = await _open(tester);
    try {
      final SayOutcome o = await answer(
        tester,
        d,
        'CHAT_MUTED',
        extra: <String, Object?>{'state': 'muted', 'until': _untilMs},
      );
      expect(o.kind, SayKind.muted);
      expect(o.state, 'muted');
      expect(o.until?.millisecondsSinceEpoch, _untilMs);
    } finally {
      await releaseGame(tester, d);
    }
  });

  testWidgets('CHAT_MUTED off: muted, state off, until null', (tester) async {
    final RollTrayDrive d = await _open(tester);
    try {
      final SayOutcome o = await answer(
        tester,
        d,
        'CHAT_MUTED',
        extra: <String, Object?>{'state': 'off', 'until': null},
      );
      expect(o.kind, SayKind.muted);
      expect(o.state, 'off');
      expect(o.until, isNull);
    } finally {
      await releaseGame(tester, d);
    }
  });

  testWidgets('CHAT_BLOCKED and CHAT_MUTED with a damaged d do not throw', (
    tester,
  ) async {
    final RollTrayDrive d = await _open(tester);
    try {
      SayOutcome o = await answer(tester, d, 'CHAT_BLOCKED');
      expect(o.kind, SayKind.blocked, reason: 'no state, no until');
      o = await answer(
        tester,
        d,
        'CHAT_MUTED',
        extra: <String, Object?>{'state': 7, 'until': 'tomorrow'},
      );
      expect(o.kind, SayKind.muted, reason: 'state and until of wrong types');
      o = await answer(
        tester,
        d,
        'CHAT_BLOCKED',
        extra: <String, Object?>{'state': 'sulking', 'until': -5},
      );
      expect(o.kind, SayKind.blocked, reason: 'a state this client lacks');
    } finally {
      await releaseGame(tester, d);
    }
  });

  testWidgets('CHAT_UNAVAILABLE is unavailable', (tester) async {
    final RollTrayDrive d = await _open(tester);
    try {
      final SayOutcome o = await answer(tester, d, 'CHAT_UNAVAILABLE');
      expect(o.kind, SayKind.unavailable);
    } finally {
      await releaseGame(tester, d);
    }
  });

  for (final String code in const <String>[
    'BAD_FIELD',
    'WRONG_PHASE',
    'GAME_OVER',
    'BAD_SEAT_TOKEN',
    'NO_SUCH_ROOM',
    'TOO_MANY_MESSAGES',
    'SOME_CODE_FROM_A_NEWER_SERVER',
  ]) {
    testWidgets('$code is failed; the controller stays connected, records no '
        'error and sends nothing more', (tester) async {
      final RollTrayDrive d = await _open(
        tester,
        delays: const <Duration>[Duration(milliseconds: 100)],
      );
      try {
        final int seq = d.controller.room!.seq;
        final int from = d.transport.sentRaw.length;
        final SayOutcome o = await answer(tester, d, code);
        await tester.pump(const Duration(milliseconds: 50));
        final String where =
            '$code: frames sent ${sentTypesSince(d.transport, from)}, phase '
            '${d.controller.phase}, errorCode ${d.controller.errorCode}';
        expect(o.kind, SayKind.failed, reason: where);
        expect(d.controller.phase, RoomPhase.connected, reason: where);
        expect(d.controller.errorCode, isNull, reason: where);
        expect(d.controller.errorMessage, isNull, reason: where);
        expect(sentTypesSince(d.transport, from), <String>[
          'say',
        ], reason: where);
        expect(d.controller.room!.seq, seq, reason: where);
        expect(d.controller.autoReconnectPending, isFalse, reason: where);
        expect(d.transport.isClosed, isFalse, reason: where);
        // Not blocked: a real later drop still schedules the reconnect.
        d.transport.endFromFarSide();
        await tester.pump();
        await tester.pump();
        expect(d.controller.autoReconnectPending, isTrue, reason: where);
      } finally {
        await releaseGame(tester, d);
      }
    });
  }

  testWidgets('after every kind of refusal the next send still goes out', (
    tester,
  ) async {
    final RollTrayDrive d = await _open(tester);
    try {
      for (final String code in const <String>[
        'RATE_LIMITED',
        'CHAT_BLOCKED',
        'CHAT_MUTED',
        'CHAT_UNAVAILABLE',
        'BAD_FIELD',
      ]) {
        await answer(tester, d, code);
      }
      final int from = d.transport.sentRaw.length;
      final _Slot ok = _Slot(d.controller.sendSay('fine'));
      await _settle(tester);
      final String id = theSayId(d.transport, from, 'after refusals');
      await pushRaw(tester, d, sayFrame(seat: 0, text: 'fine', re: id));
      expect(ok.value?.kind, SayKind.admitted);
    } finally {
      await releaseGame(tester, d);
    }
  });

  // ---------------------------------------------------------------
  // Not connected, closed.
  // ---------------------------------------------------------------
  test(
    'a controller that never connected is failed and sends nothing',
    () async {
      int connects = 0;
      final RoomController controller = RoomController(
        serverUrl: Uri.parse('wss://say-net.invalid/ws'),
        connect: (Uri url) async {
          connects += 1;
          throw StateError('no network in this test');
        },
      );
      addTearDown(controller.dispose);
      final SayOutcome o = await controller.sendSay('hi');
      expect(o.kind, SayKind.failed);
      expect(controller.phase, RoomPhase.idle);
      expect(connects, 0, reason: 'sendSay never connects');
    },
  );

  testWidgets('after the socket closed: failed, nothing sent, phase closed', (
    tester,
  ) async {
    final RollTrayDrive d = await _open(tester);
    try {
      d.transport.endFromFarSide();
      await _settle(tester);
      expect(d.controller.phase, RoomPhase.closed, reason: 'fixture');
      final int from = d.transport.sentRaw.length;
      final _Slot slot = _Slot(d.controller.sendSay('hi'));
      await _settle(tester);
      expect(slot.value?.kind, SayKind.failed);
      expect(slot.error, isNull);
      expect(d.transport.sentRaw.length, from);
      expect(d.controller.phase, RoomPhase.closed);
      expect(d.controller.errorCode, isNull);
    } finally {
      await releaseGame(tester, d);
    }
  });

  testWidgets('the socket closing while the request waits: failed, no throw', (
    tester,
  ) async {
    final RollTrayDrive d = await _open(tester);
    try {
      final int from = d.transport.sentRaw.length;
      final _Slot slot = _Slot(d.controller.sendSay('hi'));
      await _settle(tester);
      theSayId(d.transport, from, 'closed mid flight');
      d.transport.endFromFarSide();
      await _settle(tester);
      expect(slot.value?.kind, SayKind.failed);
      expect(slot.error, isNull);
      expect(d.controller.phase, isNot(RoomPhase.failed));
      expect(d.controller.errorCode, isNull);
    } finally {
      await releaseGame(tester, d);
    }
  });

  // ---------------------------------------------------------------
  // The transcript and the frames stream.
  // ---------------------------------------------------------------
  Future<void> openTranscript(WidgetTester tester, RollTrayDrive d) async {
    await d.push(tester, 'game_started', <String, Object?>{
      'turn': 0,
      'game_id': 'bbbbbbbbbbbbbbbb',
      'client_seeds': '0:seed',
    });
    await d.push(tester, 'turn', <String, Object?>{
      'seat': 0,
      'phase': 'await_roll',
      'deadline_ms': rollTrayDeadlineMs,
    });
  }

  List<String> types(RoomController c) => <String>[
    for (final Frame f in c.gameTranscript) f.type,
  ];

  testWidgets('say frames reach frames but never enter the transcript, '
      'whatever their re', (tester) async {
    final RollTrayDrive d = await _open(tester);
    try {
      final List<Frame> seen = <Frame>[];
      final StreamSubscription<Frame> sub = d.controller.frames.listen(
        seen.add,
      );
      addTearDown(sub.cancel);
      await openTranscript(tester, d);
      expect(types(d.controller), <String>['game_started', 'turn']);

      await pushRaw(tester, d, sayFrame(seat: 1, text: 'hey'));
      final int from = d.transport.sentRaw.length;
      final _Slot slot = _Slot(d.controller.sendSay('mine'));
      await _settle(tester);
      final String id = theSayId(d.transport, from, 'transcript');
      await pushRaw(tester, d, sayFrame(seat: 0, text: 'mine', re: id));
      expect(slot.value?.kind, SayKind.admitted);
      await pushRaw(
        tester,
        d,
        sayFrame(seat: 1, text: 'x', re: 'nobody-asked-this'),
      );
      await pushRaw(tester, d, sayFrame(seat: 9, text: 12345));

      final List<Frame> says = seen
          .where((Frame f) => f.type == 'say')
          .toList();
      expect(
        says,
        hasLength(4),
        reason:
            'frames saw all four says: '
            '${seen.map((Frame f) => f.type).toList()}',
      );
      expect(says[0].data, <String, Object?>{'seat': 1, 'text': 'hey'});
      expect(says[0].re, isNull);
      expect(says[1].re, id);
      expect(types(d.controller), <String>[
        'game_started',
        'turn',
      ], reason: 'no say in the transcript: ${types(d.controller)}');
      await d.push(tester, 'turn', <String, Object?>{
        'seat': 1,
        'phase': 'await_roll',
        'deadline_ms': rollTrayDeadlineMs,
      });
      expect(types(d.controller), <String>[
        'game_started',
        'turn',
        'turn',
      ], reason: 'a real frame after the says is appended normally');
    } finally {
      await releaseGame(tester, d);
    }
  });

  testWidgets('a say before any game_started leaves the transcript empty', (
    tester,
  ) async {
    final RollTrayDrive d = await _open(tester);
    try {
      await pushRaw(tester, d, sayFrame(seat: 1, text: 'early'));
      expect(d.controller.gameTranscript, isEmpty);
      await openTranscript(tester, d);
      expect(types(d.controller), <String>['game_started', 'turn']);
    } finally {
      await releaseGame(tester, d);
    }
  });

  testWidgets('a say carries no seq: no resync, the room does not move', (
    tester,
  ) async {
    final RollTrayDrive d = await _open(tester);
    try {
      final int seq = d.controller.room!.seq;
      final int from = d.transport.sentRaw.length;
      for (int i = 0; i < 5; i++) {
        await pushRaw(tester, d, sayFrame(seat: 1, text: 'line $i'));
      }
      expect(d.controller.room!.seq, seq, reason: 'seq unchanged');
      expect(d.controller.hasDesynced, isFalse);
      expect(
        sentTypesSince(d.transport, from),
        isEmpty,
        reason: 'no resume or anything else sent after five says',
      );
      expect(d.controller.phase, RoomPhase.connected);
    } finally {
      await releaseGame(tester, d);
    }
  });

  // ---------------------------------------------------------------
  // RoomConnection.say.
  // ---------------------------------------------------------------
  Future<(RoomConnection, FakeTransport)> openConnection({
    Duration requestTimeout = const Duration(seconds: 10),
  }) async {
    final FakeTransport transport = FakeTransport();
    final RoomConnection connection = RoomConnection(
      url: Uri.parse('wss://say-net.invalid/ws'),
      connect: (Uri url) async => transport,
      requestTimeout: requestTimeout,
    );
    await connection.open();
    addTearDown(connection.close);
    return (connection, transport);
  }

  group('RoomConnection.say', () {
    test(
      'requests say {"text": text} and returns the sender\'s copy',
      () async {
        final (RoomConnection connection, FakeTransport transport) =
            await openConnection();
        final Future<Frame> reply = connection.say('see you');
        await pumpEventQueue();
        expect(transport.sentRaw, hasLength(1));
        expect(frameType(transport.sentRaw.single), 'say');
        expect(frameData(transport.sentRaw.single), <String, Object?>{
          'text': 'see you',
        });
        final String id = requestIdOf(transport.sentRaw.single);
        transport.pushText(sayFrame(seat: 1, text: 'see you', re: id));
        final Frame copy = await reply;
        expect(copy.type, 'say');
        expect(copy.re, id);
        expect(copy.data, <String, Object?>{'seat': 1, 'text': 'see you'});
      },
    );

    test('an error reply completes the future with the error', () async {
      final (RoomConnection connection, FakeTransport transport) =
          await openConnection();
      Object? caught;
      final Future<Frame> reply = connection
          .say('x')
          .then(
            (Frame f) => f,
            onError: (Object e) {
              caught = e;
              return const Frame(
                type: 'none',
                id: 'none-none',
                data: <String, Object?>{},
              );
            },
          );
      await pumpEventQueue();
      final String id = requestIdOf(transport.sentRaw.single);
      transport.pushText(
        errorWith(
          re: id,
          code: 'RATE_LIMITED',
          extra: <String, Object?>{'retry_ms': 9},
        ),
      );
      await reply;
      expect(
        caught,
        isA<ProtocolErrorException>(),
        reason: 'the future must fail with the protocol error',
      );
    });

    test('no reply within requestTimeout throws RequestTimeoutException', () {
      fakeAsync((FakeAsync async) {
        final FakeTransport transport = FakeTransport();
        final RoomConnection connection = RoomConnection(
          url: Uri.parse('wss://say-net.invalid/ws'),
          connect: (Uri url) async => transport,
          requestTimeout: const Duration(milliseconds: 30),
        );
        Object? error;
        connection.open().then((_) {
          connection
              .say('hi')
              .then(
                (Frame _) {},
                onError: (Object e) {
                  error = e;
                },
              );
        });
        async.flushMicrotasks();
        expect(transport.sentRaw, hasLength(1));
        async.elapse(const Duration(milliseconds: 29));
        expect(error, isNull);
        async.elapse(const Duration(milliseconds: 2));
        expect(error, isA<RequestTimeoutException>());
        expect((error! as RequestTimeoutException).type, 'say');
        connection.close();
        async.flushMicrotasks();
      });
    });
  });
}
