// Shared helpers for the c749_* typed chat tests (order 749, X249). Wire
// frames are built here from docs/PROTOCOL.md section 42 alone: nothing in
// this file reads the client's implementation. The frame builders on
// roll_tray_harness.dart cannot carry extra keys in an error's `d`
// (`retry_ms`, `state`, `until`), so these do.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import '../net/fake_transport.dart';
import 'roll_tray_harness.dart';

int _c749Frame = 0;

String c749Frame({
  required String type,
  String? re,
  Map<String, Object?> data = const <String, Object?>{},
}) {
  _c749Frame += 1;
  return jsonEncode(<String, Object?>{
    'v': 1,
    't': type,
    'id': 'c749-id-${_c749Frame.toString().padLeft(6, '0')}',
    're': ?re,
    'd': data,
  });
}

/// The server's `say` push (section 42 rule 9): `{seat, text}`, no `seq`;
/// [re] is set only on the sender's own copy.
String sayFrame({required Object? seat, required Object? text, String? re}) =>
    c749Frame(
      type: 'say',
      re: re,
      data: <String, Object?>{'seat': seat, 'text': text},
    );

/// An `error` reply whose `d` carries [extra] next to `code` and `message`,
/// the way section 42 rules 4, 5 and 7 put `state`, `until` and `retry_ms`.
String errorWith({
  required String re,
  required String code,
  Map<String, Object?> extra = const <String, Object?>{},
}) => c749Frame(
  type: 'error',
  re: re,
  data: <String, Object?>{'code': code, 'message': code, ...extra},
);

/// The `say` requests sent from index [from] of the transport, whole.
List<Map<String, Object?>> saysSince(FakeTransport transport, int from) =>
    <Map<String, Object?>>[
      for (final String text in transport.sentRaw.skip(from))
        if (frameType(text) == 'say') decodeFrame(text),
    ];

/// The `emote` requests sent from index [from], whole.
List<Map<String, Object?>> emoteRequestsSince(
  FakeTransport transport,
  int from,
) => emotesSince(transport, from);

/// A tiny helper: the id of the single `say` request after [from], failing
/// with [scenario] and the frames seen when there is not exactly one.
String theSayId(FakeTransport transport, int from, String scenario) {
  final List<Map<String, Object?>> sent = saysSince(transport, from);
  expect(
    sent,
    hasLength(1),
    reason:
        '$scenario: expected exactly one say frame, got $sent; frames sent: '
        '${sentTypesSince(transport, from)}',
  );
  return sent.single['id']! as String;
}

/// Number of Unicode code points in [s].
int codePointCount(String s) => s.runes.length;

/// One code point as a string, so a test source never holds an invisible
/// character literally.
String cp(int codePoint) => String.fromCharCode(codePoint);
