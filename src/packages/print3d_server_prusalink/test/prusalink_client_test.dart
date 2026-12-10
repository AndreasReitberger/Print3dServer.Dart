import 'dart:async';
import 'dart:convert';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    show DigestChallenge;
import 'package:ar_rest_api_client/testing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_contract/print3d_server_contract.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_prusalink/print3d_server_prusalink.dart';
import 'package:print3d_server_prusalink/src/prusalink_parsing.dart';
import 'package:test/test.dart';

const _fixtures = 'test/fixtures/prusalink/2.1';
const _bracket = 'usb/PARTS/BRACKE~1.BGC';

void main() {
  runPrintServerContract(
    type: PrintServerType.prusaLink,
    authKind: PrintServerAuthKind.login,
    create: (setup) => PrusaLinkClient(
      setup.connection,
      setup.credentials,
      httpClient: setup.httpClient,
      timeout: setup.timeout,
      retry: setup.retry,
    ),
    fixturesDirectory: 'test/fixtures/prusalink',
    versions: const {
      '2.1': ContractExpectations(
        serverVersion: '2.1.2',
        printerIds: [prusaLinkPrinterId],
        minFiles: 2,
        metadataPath: _bracket,
        downloadPath: _bracket,
      ),
    },
  );

  final connection = ServerConnection(
    id: 'mk4',
    type: PrintServerType.prusaLink,
    name: 'MK4',
    baseUri: Uri.parse('http://printer.local'),
    authKind: PrintServerAuthKind.login,
  );
  const credentials = PrintServerCredentials(password: 'pr1nt3r-secret');

  group('with fixtures', () {
    late FixtureClient fixtures;
    late PrusaLinkClient prusa;

    setUp(() {
      fixtures = FixtureClient.fromDirectory(_fixtures);
      prusa = PrusaLinkClient(connection, credentials, httpClient: fixtures);
    });

    tearDown(() async {
      await prusa.close();
      expect(fixtures.unmatched, isEmpty);
    });

    test('reports server, name and API version', () async {
      final info = await prusa.testConnection();
      expect(info.name, 'Workshop MK4');
      expect(info.version, '2.1.2');
      expect(info.apiVersion, '2.0.0');
    });

    test('lists print files of all folders, skips firmware', () async {
      final files = await prusa.files();
      expect(files.map((f) => f.path), [
        'usb/PARTS/BRACKE~1.BGC',
        'usb/BENCHY~1.BGC',
      ]);
      final bracket = files.first;
      expect(bracket.name, 'bracket_0.4n_0.2mm_PLA_MK4_1h8m.bgcode');
      expect(bracket.group, 'parts');
      expect(bracket.size, 1352045);
      expect(bracket.modified, DateTime.utc(2025, 12, 5, 13, 6, 40));
      expect(bracket.serverId, '/usb/PARTS/BRACKE~1.BGC');
    });

    test('parses metadata with filament and thumbnails', () async {
      final file = (await prusa.files()).first;
      final meta = (await prusa.fileMetadata(file))!;
      expect(meta.estimatedPrintTime, const Duration(seconds: 4092));
      expect(meta.totalLengthMm, 9562.33);
      expect(meta.totalWeightG, 28.52);
      expect(meta.filament.single.type, 'PLA');
      expect(meta.filament.single.volumeCm3, 23.0);
      expect(meta.layerHeightMm, 0.2);
      expect(meta.nozzleDiameterMm, 0.4);
      expect(meta.objectHeightMm, 24.2);
      expect(meta.thumbnails.map((t) => t.path), [
        '/thumb/s/usb/PARTS/BRACKE~1.BGC',
        '/thumb/l/usb/PARTS/BRACKE~1.BGC',
      ]);
    });

    test('status combines telemetry and job', () async {
      final status = await prusa.status();
      expect(status.printerId, prusaLinkPrinterId);
      expect(status.state, PrinterState.printing);
      expect(status.fileName, 'bracket_0.4n_0.2mm_PLA_MK4_1h8m.bgcode');
      expect(status.progress, closeTo(0.37, 1e-9));
      expect(status.printDuration, const Duration(seconds: 1512));
      expect(status.remaining, const Duration(seconds: 2580));
      expect(status.temperatures.map((t) => (t.sensor, t.actual, t.target)), [
        ('nozzle', 214.7, 215.0),
        ('bed', 59.8, 60.0),
      ]);
    });

    test('printers reports one printer with its name', () async {
      final printers = await prusa.printers();
      expect(printers.single.id, prusaLinkPrinterId);
      expect(printers.single.name, 'Workshop MK4');
      expect(printers.single.state, PrinterState.printing);
    });

    test('webcams point to the snapshot endpoint', () async {
      final cams = await prusa.webcams();
      expect(cams.single.name, 'Buddy3D Camera');
      expect(
        cams.single.snapshotUri.toString(),
        'http://printer.local/api/v1/cameras/cam0000000001/snap',
      );
    });
  });

  group('state mapping', () {
    for (final (state, expected) in [
      ('IDLE', PrinterState.idle),
      ('READY', PrinterState.idle),
      ('FINISHED', PrinterState.idle),
      ('STOPPED', PrinterState.idle),
      ('PRINTING', PrinterState.printing),
      ('PAUSED', PrinterState.paused),
      ('ATTENTION', PrinterState.paused),
      ('ERROR', PrinterState.error),
      ('BUSY', PrinterState.unknown),
      (null, PrinterState.unknown),
    ]) {
      test('$state', () {
        expect(PrusaLinkParsing.printerState(state), expected);
      });
    }
  });

  test('metadata reads per-tool filament (XL)', () {
    final meta = PrusaLinkParsing.metadata({
      'meta': {
        'estimated_print_time': 100,
        'filament used [mm] per tool': [1200.5, 0, 300.0],
        'filament used [g] per tool': [3.5, 0, 0.9],
        'filament_type per tool': ['PLA', 'PLA', 'PETG'],
      },
    })!;
    expect(meta.filament.map((f) => (f.tool, f.lengthMm, f.type)), [
      (0, 1200.5, 'PLA'),
      (2, 300.0, 'PETG'),
    ]);
    expect(meta.totalWeightG, closeTo(4.4, 1e-9));
  });

  test('idle status without job does not request /api/v1/job', () async {
    final requests = <String>[];
    final prusa = PrusaLinkClient(
      connection,
      credentials,
      httpClient: MockClient((request) async {
        requests.add(request.url.path);
        return http.Response(
          jsonEncode({
            'printer': {'state': 'IDLE', 'temp_bed': 22.1, 'temp_nozzle': 23},
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(prusa.close);
    final status = await prusa.status();
    expect(status.state, PrinterState.idle);
    expect(status.progress, isNull);
    expect(requests, ['/api/v1/status']);
  });

  test('answers the Digest challenge with user maker', () async {
    final authorizations = <String?>[];
    final prusa = PrusaLinkClient(
      connection,
      credentials,
      httpClient: MockClient((request) async {
        final authorization = request.headers['authorization'];
        authorizations.add(authorization);
        if (authorization == null) {
          return http.Response(
            '',
            401,
            headers: {
              'www-authenticate':
                  'Digest realm="Printer API", nonce="0000abcd", qop="auth"',
            },
          );
        }
        return http.Response(
          jsonEncode({'api': '2.0.0', 'server': '2.1.2', 'name': 'MK4'}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(prusa.close);
    final info = await prusa.testConnection();
    expect(info.version, '2.1.2');
    expect(authorizations.first, isNull);
    expect(authorizations[1], startsWith('Digest username="maker"'));
    expect(authorizations[1], isNot(contains('pr1nt3r-secret')));
    // The second call reuses the nonce without a new 401.
    expect(authorizations, hasLength(3));
    expect(authorizations[2], contains('nc=00000002'));
    expect(DigestChallenge.tryParse('Digest realm="r", nonce="n"'), isNotNull);
  });

  test('API key auth sends X-Api-Key', () async {
    String? key;
    final prusa = PrusaLinkClient(
      connection.copyWith(authKind: PrintServerAuthKind.apiKey),
      const PrintServerCredentials(apiKey: 'k3y'),
      httpClient: MockClient((request) async {
        key = request.headers['x-api-key'];
        return http.Response('{"printer": {"state": "IDLE"}}', 200);
      }),
    );
    addTearDown(prusa.close);
    await prusa.status();
    expect(key, 'k3y');
  });

  test('watch polls until cancelled', () async {
    var calls = 0;
    final prusa = PrusaLinkClient(
      connection,
      credentials,
      pollInterval: const Duration(milliseconds: 10),
      httpClient: MockClient((request) async {
        calls++;
        return http.Response(
          jsonEncode({
            'printer': {'state': calls < 3 ? 'PRINTING' : 'FINISHED'},
          }),
          200,
        );
      }),
    );
    addTearDown(prusa.close);
    final states = await prusa.watch().take(3).map((s) => s.state).toList();
    expect(states, [
      PrinterState.printing,
      PrinterState.printing,
      PrinterState.idle,
    ]);
    final after = calls;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(calls, after);
  });

  test('watch reports errors and keeps polling', () async {
    var calls = 0;
    final prusa = PrusaLinkClient(
      connection,
      credentials,
      pollInterval: const Duration(milliseconds: 10),
      httpClient: MockClient((request) async {
        calls++;
        if (calls == 1) return http.Response('', 503);
        return http.Response('{"printer": {"state": "IDLE"}}', 200);
      }),
    );
    addTearDown(prusa.close);
    final events = <Object>[];
    final done = Completer<void>();
    final subscription = prusa.watch().listen((s) {
      events.add(s.state);
      if (!done.isCompleted) done.complete();
    }, onError: events.add);
    await done.future;
    await subscription.cancel();
    expect(events.first, isPrintServerException(PrintServerErrorKind.server));
    expect(events.last, PrinterState.idle);
  });
}
