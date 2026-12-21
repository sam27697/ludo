// docs/PROTOCOL.md sections 1, 2, 4, 5, 7 and 8. The protocol engine: it
// drives a WireTransport, turns each client-to-server message into a typed
// method, matches a reply back to the request that caused it by id/re, and
// surfaces every inbound frame as a stream. It holds the seat token and the
// highest seq observed, and nothing else; no board, no seat list, no turn.
//
// This file has no platform socket import of any kind. It talks only to the
// WireTransport interface in transport.dart, which is what lets it be proved
// under `flutter test` with a fake transport and no server. The real socket
// adapter is a separate file, written against the same interface.

import 'dart:async';

import '../diag_core.dart';
import 'frame.dart';
import 'snapshot.dart';
import 'transport.dart';

/// The server answered a request with an `error` frame.
/// docs/PROTOCOL.md section 7.
class ProtocolErrorException implements Exception {
  const ProtocolErrorException(this.code, this.message, this.frame);

  /// The wire's `d.code`, one of the codes in section 7. Never invented here:
  /// whatever the server sent is what this carries, including a code this
  /// client does not recognise.
  final String code;

  /// The wire's `d.message`. Empty string when absent or not a string, never
  /// null, because a caller logging it should not have to guard it.
  final String message;

  /// The error frame exactly as received.
  final Frame frame;
}

/// The transport ended while this request was outstanding, or a request was
/// made on a connection that is not open.
class ConnectionClosedException implements Exception {
  const ConnectionClosedException();
}

/// No reply arrived within the connection's `requestTimeout`.
class RequestTimeoutException implements Exception {
  const RequestTimeoutException(this.type);

  /// The `t` of the request that went unanswered.
  final String type;
}

/// Common interface for any request waiting on an inbound reply.
abstract class _PendingEntry {
  Timer get timer;
  void fail(Object error);
  bool handleFrame(Frame frame);
}

/// One pending `request()` call: the completer a reply resolves and the
/// timer that fires if none arrives.
class _PendingRequest implements _PendingEntry {
  _PendingRequest({required this.completer, required this.timer});

  final Completer<Frame> completer;
  @override
  final Timer timer;

  @override
  void fail(Object error) {
    timer.cancel();
    if (!completer.isCompleted) {
      completer.completeError(error);
    }
  }

  @override
  bool handleFrame(Frame frame) {
    timer.cancel();
    if (completer.isCompleted) {
      return true;
    }
    if (frame.type == 'error') {
      final Object? codeValue = frame.data['code'];
      final Object? messageValue = frame.data['message'];
      final String code = codeValue is String ? codeValue : '';
      final String message = messageValue is String ? messageValue : '';
      completer.completeError(ProtocolErrorException(code, message, frame));
    } else {
      completer.complete(frame);
    }
    return true;
  }
}

/// One pending `game_log` multi-part request. Accumulates frames across all
/// parts in order and completes once part == parts arrives.
class _PendingGameLog implements _PendingEntry {
  _PendingGameLog({required this.completer, required this.timer});

  final Completer<List<Frame>> completer;
  @override
  final Timer timer;

  final List<Frame> _frames = <Frame>[];
  String? _expectedGameId;
  int? _totalParts;
  int _lastPart = 0;

  @override
  void fail(Object error) {
    timer.cancel();
    if (!completer.isCompleted) {
      completer.completeError(error);
    }
  }

  @override
  bool handleFrame(Frame frame) {
    if (completer.isCompleted) {
      timer.cancel();
      return true;
    }
    if (frame.type == 'error') {
      timer.cancel();
      final Object? codeValue = frame.data['code'];
      final Object? messageValue = frame.data['message'];
      final String code = codeValue is String ? codeValue : '';
      final String message = messageValue is String ? messageValue : '';
      completer.completeError(ProtocolErrorException(code, message, frame));
      return true;
    }

    if (frame.type != 'game_log') {
      timer.cancel();
      completer.completeError(
        FrameFormatException('expected game_log, got ${frame.type}'),
      );
      return true;
    }

    final Object? gameIdValue = frame.data['game_id'];
    final Object? partValue = frame.data['part'];
    final Object? partsValue = frame.data['parts'];
    final Object? framesValue = frame.data['frames'];

    if (gameIdValue is! String ||
        partValue is! int ||
        partsValue is! int ||
        framesValue is! List) {
      timer.cancel();
      completer.completeError(
        const FrameFormatException('game_log missing or invalid fields'),
      );
      return true;
    }

    if (_totalParts == null) {
      if (partValue != 1 || partsValue < 1) {
        timer.cancel();
        completer.completeError(
          FrameFormatException(
            'invalid initial part $partValue of $partsValue',
          ),
        );
        return true;
      }
      _expectedGameId = gameIdValue;
      _totalParts = partsValue;
      _lastPart = 1;
    } else {
      if (partValue != _lastPart + 1 ||
          partsValue != _totalParts ||
          gameIdValue != _expectedGameId) {
        timer.cancel();
        completer.completeError(
          FrameFormatException(
            'out-of-sequence part $partValue of $partsValue for $gameIdValue',
          ),
        );
        return true;
      }
      _lastPart = partValue;
    }

    for (final Object? item in framesValue) {
      if (item is! Map) {
        timer.cancel();
        completer.completeError(
          const FrameFormatException('game_log frame entry is not an object'),
        );
        return true;
      }
      final Object? tValue = item['t'];
      final Object? dValue = item['d'];
      if (tValue is! String || dValue is! Map) {
        timer.cancel();
        completer.completeError(
          const FrameFormatException('game_log entry missing t or d'),
        );
        return true;
      }
      final Object? idValue = item['id'];
      final String frameId = idValue is String ? idValue : '';
      final Map<String, Object?> frameData = Map<String, Object?>.from(dValue);
      _frames.add(Frame(type: tValue, id: frameId, data: frameData));
    }

    if (_lastPart == _totalParts) {
      timer.cancel();
      completer.complete(List<Frame>.unmodifiable(_frames));
      return true;
    }

    return false;
  }
}

/// The lifecycle a single [RoomConnection] instance moves through. There is
/// no path back to [idle] once a transport has been obtained: a connection
/// that has been open and then closed does not reopen. A failed connection
/// attempt does return to [idle], because that is the one failure
/// [TransportConnector] documents as worth retrying.
enum _ConnState { idle, connecting, open, closed }

/// The one rule toggle a host picks when creating a room
/// (docs/PROTOCOL.md section 4, section 13.4). Never carries `turn_seconds`:
/// the turn timer stays the server's default, on purpose, for every room
/// this client creates. Blocks is no longer a room setting: the server
/// always creates a room with blocks off (X55).
class RoomToggles {
  const RoomToggles({this.captureBonus = true});

  final bool captureBonus;

  /// Exactly `{'capture_bonus': ..}`.
  Map<String, Object?> toJson() {
    return <String, Object?>{'capture_bonus': captureBonus};
  }

  @override
  bool operator ==(Object other) =>
      other is RoomToggles && other.captureBonus == captureBonus;

  @override
  int get hashCode => captureBonus.hashCode;
}

/// docs/PROTOCOL.md section 44.6 item 1: the frames that carry
/// `account_key` while the player is signed in.
const Set<String> kAccountKeyFrameTypes = <String>{
  'create_room',
  'join_room',
  'resume',
  'play_computer',
  'find_game',
};

/// Reads the account key to put on [kAccountKeyFrameTypes]; null sends the
/// frame without one, exactly as a guest's. `main()` points it at the app's
/// account service; tests point it at their own.
String? Function() accountKeyReader = _noAccountKey;

String? _noAccountKey() => null;

class RoomConnection {
  // The public parameter names `connect` and `requestTimeout` are pinned by
  // the frozen declaration block; they cannot become `_connect` and
  // `_requestTimeout`, which is why these cannot be initializing formals.
  RoomConnection({
    required this.url,
    required TransportConnector connect,
    Duration requestTimeout = const Duration(seconds: 10),
  }) : _connect = connect, // ignore: prefer_initializing_formals
       _requestTimeout = requestTimeout; // ignore: prefer_initializing_formals

  /// The address [open] will connect to.
  final Uri url;

  final TransportConnector _connect;
  final Duration _requestTimeout;

  _ConnState _state = _ConnState.idle;
  WireTransport? _transport;
  StreamSubscription<String>? _incomingSubscription;

  final StreamController<Frame> _framesController =
      StreamController<Frame>.broadcast();
  final Map<String, _PendingEntry> _pending = <String, _PendingEntry>{};
  final Completer<void> _doneCompleter = Completer<void>();

  /// True once [open] has completed successfully, for the lifetime of this
  /// instance. Distinct from [_state] so that [done] can tell "never
  /// connected" apart from "connected and now closed".
  bool _opened = false;

  int? _lastSeq;
  int? _seat;
  String? _seatToken;

  /// True between a successful [open] and the transport ending, by either
  /// end.
  bool get isOpen => _state == _ConnState.open;

  /// The highest `seq` seen on any inbound frame, or null before the first
  /// frame that carries one.
  int? get lastSeq => _lastSeq;

  /// This client's own seat, from `seat_assigned`, or null before one
  /// arrives.
  int? get seat => _seat;

  /// This client's seat token, from `seat_assigned`, or null before one
  /// arrives.
  String? get seatToken => _seatToken;

  /// Every inbound frame, in arrival order, including frames that also
  /// completed a pending request. Broadcast; late subscribers miss what
  /// already arrived. Closes when the connection does, and never emits an
  /// error.
  Stream<Frame> get frames => _framesController.stream;

  /// Completes when the connection is over, by either end, and never with an
  /// error. Completes immediately if [open] was never called successfully.
  Future<void> get done =>
      _opened ? _doneCompleter.future : Future<void>.value();

  /// Opens the transport via the connector. Throws whatever the connector
  /// throws if it cannot connect. Calling it on an already-open connection
  /// throws [StateError].
  Future<void> open() async {
    if (_state != _ConnState.idle) {
      throw StateError('RoomConnection.open: already open or already closed');
    }
    _state = _ConnState.connecting;
    final WireTransport transport;
    try {
      transport = await _connect(url);
    } catch (error) {
      diagD('net', 'socket_open_failed', <String, Object?>{
        'err': error.runtimeType.toString(),
      });
      if (_state == _ConnState.connecting) {
        _state = _ConnState.idle;
      }
      rethrow;
    }
    if (_state == _ConnState.closed) {
      // close() ran while the connect attempt was in flight. This transport
      // is now unwanted; do not wire it up, just let it go.
      unawaited(transport.close());
      return;
    }
    _transport = transport;
    _state = _ConnState.open;
    _opened = true;
    diagD('net', 'socket_open');
    _incomingSubscription = transport.incoming.listen(
      _handleIncomingText,
      onError: (Object _, StackTrace _) {},
    );
    unawaited(transport.done.then((_) => _finishClosing()));
  }

  /// Closes the transport. Idempotent. Every outstanding request completes
  /// with [ConnectionClosedException].
  Future<void> close() async {
    final WireTransport? transport = _transport;
    _finishClosing();
    if (transport != null) {
      await transport.close();
    }
  }

  void _finishClosing() {
    if (_state == _ConnState.closed) {
      return;
    }
    _state = _ConnState.closed;
    diagD('net', 'socket_closed', <String, Object?>{
      'pending': _pending.length,
    });
    unawaited(_incomingSubscription?.cancel());
    final List<_PendingEntry> outstanding = _pending.values.toList();
    _pending.clear();
    for (final _PendingEntry pending in outstanding) {
      pending.fail(const ConnectionClosedException());
    }
    if (!_framesController.isClosed) {
      unawaited(_framesController.close());
    }
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
  }

  void _handleIncomingText(String text) {
    final Frame frame;
    try {
      frame = Frame.decode(text);
    } on FrameFormatException {
      // Rule: a malformed inbound frame is dropped and the connection
      // survives it. It never reaches `frames` and is never acted on.
      diagW('net', 'frame_malformed', <String, Object?>{'len': text.length});
      return;
    }

    final int? seq = frame.seq;
    if (seq != null && (_lastSeq == null || seq > _lastSeq!)) {
      _lastSeq = seq;
    }

    if (frame.type == 'error') {
      // Order X307: the code only, never the message or the data.
      final Object? codeValue = frame.data['code'];
      diagD('net', 'protocol_error', <String, Object?>{
        'code': codeValue is String ? codeValue : '',
      });
    }

    if (frame.type == 'seat_assigned') {
      final Object? seatValue = frame.data['seat'];
      final Object? tokenValue = frame.data['seat_token'];
      if (seatValue is int &&
          seatValue >= 0 &&
          seatValue <= 3 &&
          tokenValue is String) {
        _seat = seatValue;
        _seatToken = tokenValue;
      }
    }

    if (!_framesController.isClosed) {
      _framesController.add(frame);
    }

    final String? re = frame.re;
    if (re == null) {
      return;
    }
    final _PendingEntry? pending = _pending[re];
    if (pending == null) {
      return;
    }
    if (pending.handleFrame(frame)) {
      _pending.remove(re);
    }
  }

  /// Sends `{v:1, t:type, id:<fresh>, d:data}` and completes with the frame
  /// whose `re` equals that `id`.
  ///
  /// Completes with [ProtocolErrorException] when that frame is an `error`,
  /// with [RequestTimeoutException] after `requestTimeout`, and with
  /// [ConnectionClosedException] if the connection ends first or was never
  /// open.
  Future<Frame> request(String type, Map<String, Object?> data) async {
    if (_state != _ConnState.open || _transport == null) {
      throw const ConnectionClosedException();
    }
    final String id = newMessageId();
    final Frame frame = Frame(
      type: type,
      id: id,
      data: _withAccountKey(type, data),
    );
    final String text = frame.encode();

    final Completer<Frame> completer = Completer<Frame>();
    final Timer timer = Timer(_requestTimeout, () {
      final _PendingEntry? pending = _pending.remove(id);
      if (pending != null) {
        pending.fail(RequestTimeoutException(type));
      }
    });
    // Registered before send() so a transport that replies synchronously
    // (as a fake in a test may) always finds a match.
    _pending[id] = _PendingRequest(completer: completer, timer: timer);
    _transport!.send(text);
    return completer.future;
  }

  /// [data] with `account_key` added when [type] is one of
  /// [kAccountKeyFrameTypes] and [accountKeyReader] gives a key; [data] as
  /// it is otherwise.
  static Map<String, Object?> _withAccountKey(
    String type,
    Map<String, Object?> data,
  ) {
    if (!kAccountKeyFrameTypes.contains(type) ||
        data.containsKey('account_key')) {
      return data;
    }
    final String? key = accountKeyReader();
    if (key == null || key.isEmpty) {
      return data;
    }
    return <String, Object?>{...data, 'account_key': key};
  }

  /// Sends `create_room`. `d` is always `{name, players}` plus, when given,
  /// a `rules` key: [rules] as-is, or [toggles] via [RoomToggles.toJson].
  /// Passing both is a caller error, thrown before anything is sent. [open]
  /// (docs/PROTOCOL.md section 33 item 1) is carried only when given.
  Future<RoomSnapshot> createRoom({
    required String name,
    required int players,
    RulesConfig? rules,
    RoomToggles? toggles,
    String? install,
    bool? open,
  }) async {
    if (rules != null && toggles != null) {
      throw ArgumentError('createRoom: pass rules or toggles, not both');
    }
    final Map<String, Object?> data = <String, Object?>{
      'name': name,
      'players': players,
      if (rules != null) 'rules': rules.toJson(),
      if (toggles != null) 'rules': toggles.toJson(),
      'install': ?install,
      'open': ?open,
    };
    final Frame frame = await request('create_room', data);
    return _asRoomSnapshot(frame);
  }

  Future<RoomSnapshot> joinRoom({
    required String code,
    required String name,
    String? install,
  }) async {
    final Frame frame = await request('join_room', <String, Object?>{
      'code': code,
      'name': name,
      'install': ?install,
    });
    return _asRoomSnapshot(frame);
  }

  Future<RoomSnapshot> resume({
    required String code,
    required String seatToken,
  }) async {
    final Frame frame = await request('resume', <String, Object?>{
      'code': code,
      'seat_token': seatToken,
    });
    return _asRoomSnapshot(frame);
  }

  Future<RoomSnapshot> setPlayers(int players) async {
    final Frame frame = await request('set_players', <String, Object?>{
      'players': players,
    });
    return _asRoomSnapshot(frame);
  }

  /// Sends `{v:1, t:type, id:<fresh>, d:data}` and returns the id, without
  /// waiting for an answer: no pending entry is registered and no timer is
  /// started, so nothing is left running when the server never replies. The
  /// answer, if any, arrives on [frames] with `re` equal to the returned id.
  ///
  /// Throws [ConnectionClosedException] when the connection is not open,
  /// exactly as [request] does.
  String sendOnly(String type, Map<String, Object?> data) {
    if (_state != _ConnState.open || _transport == null) {
      throw const ConnectionClosedException();
    }
    final String id = newMessageId();
    final Frame frame = Frame(type: type, id: id, data: data);
    _transport!.send(frame.encode());
    return id;
  }

  Future<Frame> setSeed(String clientSeed) {
    return request('set_seed', <String, Object?>{'client_seed': clientSeed});
  }

  Future<Frame> startGame() {
    return request('start_game', const <String, Object?>{});
  }

  /// docs/PROTOCOL.md section 16.1: `rematch` carries no payload field,
  /// from any seated player, in FINISHED to open a fresh LOBBY or in a
  /// rematch LOBBY to accept. The answer (section 16.2, 16.3) is the `room`
  /// broadcast itself, the requester's own copy carrying `re` set to this
  /// request's id; that frame also reaches [frames], unparsed, like every
  /// other inbound frame, but a `re` set to one of this connection's own
  /// request ids is not a push a caller's reducer should act on twice, so
  /// the frame this method's own future completes with is the one copy of
  /// it a caller is meant to apply.
  Future<Frame> rematch() {
    return request('rematch', const <String, Object?>{});
  }

  Future<Frame> roll() {
    return request('roll', const <String, Object?>{});
  }

  /// docs/PROTOCOL.md section 25.1: one of the twelve preset ids, never
  /// text. The answer is the sender's own `emote` copy, `re` set; that copy
  /// is the acknowledgement.
  Future<Frame> emote(String id) {
    return request('emote', <String, Object?>{'emote': id});
  }

  /// docs/PROTOCOL.md section 50.4 item 1: asks for the quick message
  /// catalog, without waiting. The answer and every later push arrive on
  /// [frames] as `quick_catalog`. Returns the request id.
  String askQuickCatalog() {
    return sendOnly('quick_catalog', const <String, Object?>{});
  }

  /// docs/PROTOCOL.md section 50.8: suggests one quick message. The answer is
  /// an empty `suggest_quick` with `re` set. The text is sent as given and is
  /// never logged or kept here.
  Future<Frame> suggestQuick(String text) {
    return request('suggest_quick', <String, Object?>{'text': text});
  }

  /// docs/PROTOCOL.md section 42 rule 1: one typed line. The answer is the
  /// sender's own `say` copy, `re` set. The text is sent as given and is
  /// never logged or kept here.
  Future<Frame> say(String text) {
    return request('say', <String, Object?>{'text': text});
  }

  /// docs/PROTOCOL.md section 30 rule 4: declines the pending shared release.
  Future<Frame> declineRelease() {
    return request('decline_release', const <String, Object?>{});
  }

  /// docs/PROTOCOL.md section 21.1: `face` is the queued face this move
  /// spends, carried on the wire only when given. Absent, the server spends
  /// `defaultFace`.
  Future<Frame> move(int token, {int? face}) {
    return request('move', <String, Object?>{'token': token, 'face': ?face});
  }

  /// docs/PROTOCOL.md section 28 rule 4: host only, in a game. Asks the
  /// server to retire the seat, whose socket must be down. The answer is the
  /// `seat_retired` broadcast itself, the host's own copy carrying `re` set
  /// to this request's id; a refusal is a [ProtocolErrorException].
  Future<Frame> kick(int seat) {
    return request('kick', <String, Object?>{'seat': seat});
  }

  /// docs/PROTOCOL.md section 33 item 3: asks for a seat among strangers.
  /// The answer is `room` (seated at once, after `seat_assigned`) or
  /// `queued`; [ticket] re-attaches a ticket held from a dropped socket.
  Future<Frame> findGame({
    required String name,
    required String install,
    String? ticket,
  }) {
    return request('find_game', <String, Object?>{
      'name': name,
      'install': install,
      'ticket': ?ticket,
    });
  }

  /// docs/PROTOCOL.md section 33 item 4: leaves the waiting line. Answered by
  /// `find_cancelled`, also when no ticket was held.
  Future<Frame> cancelFind() {
    return request('cancel_find', const <String, Object?>{});
  }

  /// docs/PROTOCOL.md section 34 item 2: a new room against computer seats.
  /// Answered by `room` (after `seat_assigned`). With [awaitSeed] (section
  /// 45) the room stays in its lobby until this seat's `set_seed`, which
  /// starts the game.
  Future<RoomSnapshot> playComputer({
    required String name,
    required int players,
    String? install,
    String? clientSeed,
    bool awaitSeed = false,
  }) async {
    final Frame frame = await request('play_computer', <String, Object?>{
      'name': name,
      'players': players,
      'install': ?install,
      'client_seed': ?clientSeed,
      if (awaitSeed) 'await_seed': true,
    });
    return _asRoomSnapshot(frame);
  }

  /// docs/PROTOCOL.md section 34 item 3: host only, fills every free seat of
  /// an open lobby with a computer seat and starts the game. The answer is
  /// the first frame of the fill, the host's copy carrying `re`.
  Future<Frame> fillComputer() {
    return request('fill_computer', const <String, Object?>{});
  }

  Future<Frame> leaveRoom() {
    return request('leave_room', const <String, Object?>{});
  }

  Future<Frame> ping() {
    return request('ping', const <String, Object?>{});
  }

  /// C-304 rule 1: sends `game_log` `{}` and completes with the frames of all
  /// its parts, in part order, once part == parts has arrived.
  ///
  /// Completes with [ProtocolErrorException] on an `error` reply,
  /// [RequestTimeoutException] after `requestTimeout`, [FrameFormatException]
  /// on a part that breaks sequence or carries invalid fields, and
  /// [ConnectionClosedException] if the connection ends first or was never
  /// open.
  Future<List<Frame>> gameLog() async {
    if (_state != _ConnState.open || _transport == null) {
      throw const ConnectionClosedException();
    }
    final String id = newMessageId();
    final Frame frame = Frame(
      type: 'game_log',
      id: id,
      data: const <String, Object?>{},
    );
    final String text = frame.encode();

    final Completer<List<Frame>> completer = Completer<List<Frame>>();
    final Timer timer = Timer(_requestTimeout, () {
      final _PendingEntry? pending = _pending.remove(id);
      if (pending != null) {
        pending.fail(const RequestTimeoutException('game_log'));
      }
    });
    // Registered before send() so a transport that replies synchronously
    // (as a fake in a test may) always finds a match.
    _pending[id] = _PendingGameLog(completer: completer, timer: timer);
    _transport!.send(text);
    return completer.future;
  }

  RoomSnapshot _asRoomSnapshot(Frame frame) {
    if (frame.type != 'room') {
      throw FrameFormatException('expected room, got ${frame.type}');
    }
    return RoomSnapshot.fromJson(frame.data);
  }
}
