// Holds one real room open so tool/device_link_probe.sh has a live room link
// to tap. It drives the client's own network stack, RoomConnection over
// WsTransport, as tool/wire_smoke.dart does.
//
//   dart run tool/hold_room.dart [--target wss://ludo.provefair.app]
//       [--client-build N] [--max-seconds N]
//
// It creates a room with two seats as SmokeHost and prints
//   hold-room: link <linkId>
// then stays connected (dart:io answers the server's pings) until SIGTERM or
// --max-seconds, sends leave_room and exits 0. A refusal or a close prints
//   hold-room: error <code>
// and exits 1. A bad command line exits 2 without connecting.
//
// A guest who taps the link is seated with no approval step: join_room by
// `link` seats at once whatever guest_approval says, which governs typed
// codes only (docs/PROTOCOL.md section 31 items 2 and 3).
//
// --client-build goes out as the Ludo-Client-Build header. A server with a
// minimum build refuses a connection without it (section 27), so against
// production pass the number the probe apk was built with.
// ignore_for_file: avoid_print

import 'dart:async';
import 'dart:io';

import 'package:ludo_client/src/net/connection.dart';
import 'package:ludo_client/src/net/frame.dart';
import 'package:ludo_client/src/net/snapshot.dart';
import 'package:ludo_client/src/net/ws_transport.dart';

const String kHostName = 'SmokeHost';

/// One fixed install id, so daily runs do not add a new guest each time.
const String kInstallId = 'deviceSmokeHoldRoomInstall000001';

const String kUsage =
    'usage: dart run tool/hold_room.dart [--target ws(s)://host] '
    '[--client-build N] [--max-seconds N]';

Future<void> main(List<String> arguments) async {
  Uri target = Uri.parse('wss://ludo.provefair.app');
  int? clientBuild;
  int maxSeconds = 420;

  for (int i = 0; i < arguments.length; i += 2) {
    final String flag = arguments[i];
    final String? value = i + 1 < arguments.length ? arguments[i + 1] : null;
    final int? number = value == null ? null : int.tryParse(value);
    final Uri? url = value == null ? null : Uri.tryParse(value);
    if (flag == '--target' &&
        url != null &&
        (url.scheme == 'ws' || url.scheme == 'wss') &&
        url.host.isNotEmpty) {
      target = url;
    } else if (flag == '--client-build' && number != null && number >= 1) {
      clientBuild = number;
    } else if (flag == '--max-seconds' && number != null && number >= 1) {
      maxSeconds = number;
    } else {
      stderr.writeln('hold-room: bad argument: $flag ${value ?? ''}');
      stderr.writeln(kUsage);
      exit(2);
    }
  }

  // Completes once: with null when it is time to leave, with a code when the
  // server refused or the connection ended.
  final Completer<String?> end = Completer<String?>();
  void finish(String? code) {
    if (!end.isCompleted) {
      end.complete(code);
    }
  }

  ProcessSignal.sigterm.watch().listen((ProcessSignal _) => finish(null));
  Timer(Duration(seconds: maxSeconds), () => finish(null));

  final RoomConnection connection = RoomConnection(
    url: target,
    connect: (Uri url) => connectWsTransport(url, clientBuild: clientBuild),
  );

  String? failure;
  bool inRoom = false;
  try {
    await connection.open();
    // An error that answers no request, UPDATE_REQUIRED for one, reaches
    // only this stream.
    connection.frames.listen((Frame frame) {
      if (frame.type == 'error' && frame.re == null) {
        finish('${frame.data['code']}');
      }
    });
    unawaited(connection.done.then((_) => finish('CONNECTION_CLOSED')));
    final RoomSnapshot? room = await Future.any(<Future<RoomSnapshot?>>[
      connection.createRoom(name: kHostName, players: 2, install: kInstallId),
      end.future.then((String? _) => null),
    ]);
    if (room != null) {
      inRoom = true;
      if (room.linkId.isEmpty) {
        finish('NO_LINK_ID');
      } else {
        print('hold-room: link ${room.linkId}');
      }
    }
    failure = await end.future;
    if (failure == null && inRoom) {
      await connection.leaveRoom();
      print('hold-room: left the room');
    }
  } catch (error) {
    // A code the server already sent wins over the close that followed it.
    failure = (end.isCompleted ? await end.future : null) ?? describe(error);
  }

  if (failure != null) {
    print('hold-room: error $failure');
  }
  await connection.close().timeout(
    const Duration(seconds: 5),
    onTimeout: () {},
  );
  await stdout.flush();
  exit(failure == null ? 0 : 1);
}

/// The server's code where there is one; otherwise what went wrong here.
String describe(Object error) {
  if (error is ProtocolErrorException) {
    return error.code;
  }
  if (error is RequestTimeoutException) {
    return 'REQUEST_TIMEOUT (${error.type})';
  }
  if (error is ConnectionClosedException) {
    return 'CONNECTION_CLOSED';
  }
  return 'CONNECT_FAILED ($error)';
}
