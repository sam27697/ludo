// Order 745: no test reaches the live /app-floor.
//
// Written from the order text alone. `appFloorFetcherOverride` does not exist
// until the implementer's lib/src/app_floor.dart change lands, so this file
// does not compile on a tree without it; that is expected.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/app.dart';
import 'package:ludo_client/src/app_floor.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../integration_test/support/offline_seams.dart';

/// Every request the recording client saw, as (method, url).
class _Recorder {
  final List<Uri> urls = <Uri>[];

  List<Uri> get floorRequests =>
      urls.where((Uri u) => u.path.endsWith('/app-floor')).toList();
}

class _FakeResponse extends Stream<List<int>> implements HttpClientResponse {
  _FakeResponse(this._body);

  final List<int> _body;

  @override
  int get statusCode => HttpStatus.ok;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(_body).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeRequest implements HttpClientRequest {
  _FakeRequest(this._body);

  final List<int> _body;

  @override
  Future<HttpClientResponse> close() =>
      Future<HttpClientResponse>.value(_FakeResponse(_body));

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// Records every request. With [serve] set, a request for /app-floor is
/// answered 200 with that body; otherwise it throws.
class _RecordingClient implements HttpClient {
  _RecordingClient(this.recorder, this.serve);

  final _Recorder recorder;
  final String? serve;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    recorder.urls.add(url);
    if (url.path.endsWith('/app-floor') && serve != null) {
      return Future<HttpClientRequest>.value(_FakeRequest(utf8.encode(serve!)));
    }
    return Future<HttpClientRequest>.error(
      SocketException('c745: request to $url refused'),
    );
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _RecordingOverrides extends HttpOverrides {
  _RecordingOverrides(this.recorder, {this.serve});

  final _Recorder recorder;
  final String? serve;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _RecordingClient(recorder, serve);
}

/// The package root, whether the run started there or at the repo root.
Directory _clientRoot() {
  final List<String> candidates = <String>[
    '.',
    'packages/ludo_client',
    '../packages/ludo_client',
  ];
  for (final String c in candidates) {
    if (Directory('$c/integration_test').existsSync()) {
      return Directory(c);
    }
  }
  fail(
    'c745: cannot find packages/ludo_client/integration_test from cwd '
    '${Directory.current.path}; tried $candidates',
  );
}

/// [source] with block comments and whole-line or trailing `//` comments
/// removed, so a commented-out statement does not count as code.
String _code(String source) => source
    .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '')
    .split('\n')
    .map((String l) => l.replaceFirst(RegExp(r'//.*$'), ''))
    .join('\n');

void main() {
  tearDown(() {
    appFloorFetcherOverride = null;
  });

  test('case 1: override set -> default fetcher returns the override value '
      'and touches no network', () async {
    final _Recorder recorder = _Recorder();
    int calls = 0;
    appFloorFetcherOverride = () async {
      calls += 1;
      return null;
    };
    final int? got = await HttpOverrides.runWithHttpOverrides(
      () => defaultAppFloorFetcher(),
      _RecordingOverrides(recorder),
    );
    expect(
      got,
      isNull,
      reason: 'c745 case 1: expected null from the override, got $got',
    );
    expect(
      calls,
      1,
      reason: 'c745 case 1: override should run once, ran $calls times',
    );
    expect(
      recorder.urls,
      isEmpty,
      reason:
          'c745 case 1: expected zero requests with the override set, '
          'recorded ${recorder.urls}',
    );
  });

  test(
    'case 1b: override value is passed through, not replaced by a fetch',
    () async {
      final _Recorder recorder = _Recorder();
      appFloorFetcherOverride = () async => 77;
      final int? got = await HttpOverrides.runWithHttpOverrides(
        () => defaultAppFloorFetcher(),
        _RecordingOverrides(recorder, serve: '{"min_build":5}'),
      );
      expect(
        got,
        77,
        reason: 'c745 case 1b: expected 77 from override, got $got',
      );
      expect(recorder.urls, isEmpty, reason: 'c745 case 1b: network was used');
    },
  );

  test(
    'case 2: override null -> default fetcher still asks /app-floor',
    () async {
      final _Recorder recorder = _Recorder();
      appFloorFetcherOverride = null;
      final int? got = await HttpOverrides.runWithHttpOverrides(
        () => defaultAppFloorFetcher(),
        _RecordingOverrides(recorder, serve: '{"min_build":5}'),
      );
      expect(
        got,
        5,
        reason:
            'c745 case 2: production default must fetch; expected 5, got $got, '
            'recorded ${recorder.urls}',
      );
      expect(
        recorder.floorRequests.map((Uri u) => u.path).toList(),
        <String>['/app-floor'],
        reason:
            'c745 case 2: expected exactly one GET /app-floor, recorded '
            '${recorder.urls}',
      );
    },
  );

  test('case 3: every integration test installs the offline seams', () {
    final Directory root = _clientRoot();
    final List<File> tests = Directory('${root.path}/integration_test')
        .listSync()
        .whereType<File>()
        .where((File f) => f.path.endsWith('_test.dart'))
        .toList();
    expect(
      tests,
      isNotEmpty,
      reason: 'c745 case 3: no integration_test/*_test.dart under ${root.path}',
    );
    final List<String> missing = <String>[
      for (final File f in tests)
        if (!RegExp(
          r'^\s*installOfflineSeams\(\)\s*;',
          multiLine: true,
        ).hasMatch(_code(f.readAsStringSync())))
          f.uri.pathSegments.last,
    ];
    expect(
      missing,
      isEmpty,
      reason:
          'c745 case 3: these integration tests never call '
          'installOfflineSeams() on a code line (comments do not count): '
          '$missing',
    );

    final File seams = File(
      '${root.path}/integration_test/support/offline_seams.dart',
    );
    expect(
      seams.existsSync(),
      isTrue,
      reason:
          'c745 case 3: integration_test/support/offline_seams.dart missing',
    );
    expect(
      RegExp(
        r'^\s*appFloorFetcherOverride\s*=\s*\(\)\s*async\s*=>\s*null\s*;',
        multiLine: true,
      ).hasMatch(_code(seams.existsSync() ? seams.readAsStringSync() : '')),
      isTrue,
      reason:
          'c745 case 3: offline_seams.dart has no real (uncommented) '
          'statement `appFloorFetcherOverride = () async => null;`',
    );
  });

  testWidgets('case 4: default LudoApp with the seam set requests no '
      '/app-floor', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final _Recorder recorder = _Recorder();
    installOfflineSeams();
    await HttpOverrides.runWithHttpOverrides(() async {
      await tester.pumpWidget(const LudoApp());
      for (int i = 0; i < 6; i += 1) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 11));
    }, _RecordingOverrides(recorder));
    expect(
      recorder.floorRequests,
      isEmpty,
      reason:
          'c745 case 4: default LudoApp reached /app-floor: '
          '${recorder.floorRequests}; all requests ${recorder.urls}',
    );
  });
}
