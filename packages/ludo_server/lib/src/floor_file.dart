/// `docs/PROTOCOL.md` section 27 rule 3a: the update floor can be raised
/// while the server runs, without a restart.
///
/// `MIN_CLIENT_BUILD` in the environment is read once, at start. When
/// `MIN_CLIENT_BUILD_FILE` names a file, the server also reads that file
/// every [kFloorFilePollInterval]; the floor it applies is the larger of the
/// two. The release lane writes the file when a mandatory release is live on
/// Google Play, so raising the floor no longer depends on someone editing
/// `.env` and redeploying.
///
/// The file holds one number, the same shape `MIN_CLIENT_BUILD` takes. A
/// file that is missing or empty gives the environment value. A file that
/// cannot be read or does not hold that shape changes nothing: the floor
/// already applied stays, and one line says so. A bad file must never drop
/// the floor to zero or refuse every player.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'client_build.dart';

/// How often the floor file is read.
const Duration kFloorFilePollInterval = Duration(seconds: 30);

/// Reads [file] and applies the larger of its value and [envFloor] through
/// [apply], once at [start] and then every [interval].
class FloorFileWatcher {
  FloorFileWatcher({
    required this.file,
    required this.envFloor,
    required this.apply,
    this.interval = kFloorFilePollInterval,
    this.label = 'floor',
    this.key = 'min_build',
    void Function(String line)? log,
  }) : _log = log ?? _printLine;

  final File file;

  /// The `MIN_CLIENT_BUILD` the server started with. The floor never goes
  /// below it, whatever the file says.
  final int envFloor;

  /// Called with the new floor each time it changes.
  final void Function(int floor) apply;

  final Duration interval;

  /// What the log lines call the file and the value. The update floor logs
  /// `floor min_build=N`; the newest live build (section 40 rule 5) passes
  /// a null [label] and the key `latest_build`, and logs `latest_build=N`.
  final String? label;
  final String key;

  final void Function(String line) _log;

  Timer? _timer;
  int? _applied;
  bool _reportedBad = false;

  /// The floor last passed to [apply], or null before the first [poll].
  int? get applied => _applied;

  /// Polls once now, then every [interval] until [stop].
  Future<void> start() async {
    await poll();
    _timer = Timer.periodic(interval, (_) => unawaited(poll()));
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// One read of the file. Never throws.
  Future<void> poll() async {
    final int? fromFile;
    try {
      fromFile = await _read();
    } on Object catch (error) {
      if (!_reportedBad) {
        _reportedBad = true;
        _log('${label ?? key} file unusable, keeping '
            '$key=${_applied ?? envFloor}: $error');
      }
      _applied ??= envFloor;
      return;
    }
    _reportedBad = false;
    final int floor = math.max(envFloor, fromFile ?? 0);
    if (floor == _applied) {
      return;
    }
    _applied = floor;
    apply(floor);
    _log(label == null ? '$key=$floor' : '$label $key=$floor');
  }

  /// Null when the file is missing or empty; throws on anything else that
  /// is not a valid floor.
  Future<int?> _read() async {
    if (!await file.exists()) {
      return null;
    }
    final String raw = (await file.readAsString()).trim();
    if (raw.isEmpty) {
      return null;
    }
    return parseMinClientBuild(raw);
  }
}

void _printLine(String line) {
  // ignore: avoid_print
  print(line);
}
