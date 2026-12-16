import 'dart:convert';

import 'package:ar_rest_api_client/ar_rest_api_client.dart' show AuthTokens;
import 'package:ar_rest_api_client/testing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_contract/print3d_server_contract.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_moonraker/print3d_server_moonraker.dart';
import 'package:test/test.dart';

const _fixtures = 'test/fixtures/moonraker/v0.9';

void main() {
  runPrintServerContract(
    type: PrintServerType.moonraker,
    create: (setup) => MoonrakerClient(
      setup.connection,
      setup.credentials,
      httpClient: setup.httpClient,
      timeout: setup.timeout,
      retry: setup.retry,
    ),
    fixturesDirectory: 'test/fixtures/moonraker',
    versions: const {
      'v0.9': ContractExpectations(
        serverVersion: 'v0.9.3-12-gabcdef1',
        printerIds: [moonrakerPrinterId],
        minFiles: 2,
        metadataPath: 'parts/bracket.gcode',
        downloadPath: 'parts/bracket.gcode',
        jobCount: 5,
      ),
      'v0.11': ContractExpectations(
        serverVersion: 'v0.11.0-4-gabcdef1',
        printerIds: [moonrakerPrinterId],
        minFiles: 3,
        metadataPath: 'plates/enclosure_clip.gcode',
        downloadPath: 'plates/enclosure_clip.gcode',
        jobCount: 4,
      ),
    },
  );

  final connection = ServerConnection(
    id: 'voron',
    type: PrintServerType.moonraker,
    name: 'Voron 2.4',
    baseUri: Uri.parse('http://printer.local'),
  );

  http.Response json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );

  group('with fixtures', () {
    late FixtureClient fixtures;
    late MoonrakerClient moonraker;

    setUp(() {
      fixtures = FixtureClient.fromDirectory(_fixtures);
      moonraker = MoonrakerClient(
        connection,
        PrintServerCredentials.none,
        httpClient: fixtures,
      );
    });

    tearDown(() async {
      await moonraker.close();
      expect(fixtures.unmatched, isEmpty);
    });

    test('sends no auth for trusted clients', () async {
      final info = await moonraker.testConnection();
      expect(info.name, 'voron');
      expect(info.apiVersion, '1.5.0');
      expect(
        fixtures.requests.first.headers.keys,
        isNot(contains('x-api-key')),
      );
    });

    test('parses metadata with thumbnails and filament', () async {
      final file = (await moonraker.files()).last;
      expect(file.group, 'parts');
      expect(file.modified, DateTime.utc(2026, 11, 30, 18, 4));

      final metadata = (await moonraker.fileMetadata(file))!;
      expect(metadata.estimatedPrintTime, const Duration(seconds: 5421));
      expect(metadata.totalLengthMm, 6231.5);
      expect(metadata.totalWeightG, 18.6);
      expect(metadata.filament.single.type, 'PETG');
      expect(metadata.slicer, 'PrusaSlicer');
      expect(metadata.nozzleDiameterMm, 0.4);
      expect(metadata.thumbnails.map((t) => t.width), [32, 300]);
      expect(
        metadata.thumbnails.last.path,
        'server/files/gcodes/parts/.thumbs/bracket-300x300.png',
      );
    });

    test('parses history jobs and totals', () async {
      final page = await moonraker.jobHistory(limit: 2, cursor: '2');
      expect(page.nextCursor, '4');
      expect(page.total, 5);
      final deleted = page.items.first;
      expect(deleted.status, PrintJobStatus.cancelled);
      expect(deleted.fileName, 'clip.gcode');
      expect(deleted.filePath, isNull, reason: 'file no longer exists');
      expect(page.items.last.filament.single.type, 'PLA');
      expect(page.items.last.printDuration, const Duration(seconds: 5701));

      final totals = await moonraker.historyTotals();
      expect(totals.totalJobs, 5);
      expect(totals.longestPrint, const Duration(seconds: 5701));
      expect(totals.totalFilamentUsedMm, 15095.7);
    });

    test('reports status with remaining time and temperatures', () async {
      final status = await moonraker.status();
      expect(status.state, PrinterState.printing);
      expect(status.fileName, 'parts/bracket.gcode');
      expect(status.progress, 0.42);
      expect(status.remaining!.inSeconds, closeTo(3172, 1));
      expect(
        status.temperatures.map((t) => t.sensor),
        containsAll(['extruder', 'heater_bed']),
      );
    });
  });

  group('with v0.11 fixtures', () {
    // Shaped after the Moonraker 0.11 documentation and sources, not
    // recorded from a device.
    late FixtureClient fixtures;
    late MoonrakerClient moonraker;

    setUp(() {
      fixtures = FixtureClient.fromDirectory('test/fixtures/moonraker/v0.11');
      moonraker = MoonrakerClient(
        connection,
        PrintServerCredentials.none,
        httpClient: fixtures,
      );
    });

    tearDown(() async {
      await moonraker.close();
      expect(fixtures.unmatched, isEmpty);
    });

    test('reads server and printer info', () async {
      final info = await moonraker.testConnection();
      expect(info.name, 'trident');
      expect(info.version, 'v0.11.0-4-gabcdef1');
    });

    test('discovers extended Klipper objects', () async {
      final objects = await moonraker.printerObjects();
      expect(objects.genericHeaters, ['heater_generic chamber']);
      expect(objects.temperatureFans, ['temperature_fan exhaust']);
      expect(objects.macros, contains('_CLIENT_VARIABLE'));
      expect(objects.filamentSensors, ['filament_motion_sensor encoder']);
    });

    test('reports chamber, temperature fan and sensor readings', () async {
      final status = await moonraker.status();
      expect(status.state, PrinterState.printing);
      expect(status.progress, 0.38);
      final temperatures = {for (final t in status.temperatures) t.sensor: t};
      expect(temperatures['heater_generic chamber']!.target, 50.0);
      expect(temperatures['heater_generic chamber']!.power, 0.83);
      expect(temperatures['temperature_fan exhaust']!.actual, 41.5);
      expect(temperatures['temperature_sensor raspberry_pi']!.actual, 52.1);
    });

    test('reads metadata of a newer slicer', () async {
      final file = (await moonraker.files()).firstWhere(
        (f) => f.path == 'plates/enclosure_clip.gcode',
      );
      final metadata = (await moonraker.fileMetadata(file))!;
      expect(metadata.slicer, 'OrcaSlicer');
      expect(metadata.filament.single.type, 'ABS');
      expect(metadata.thumbnails.map((t) => t.width), [48, 300]);
    });

    test('maps history jobs with auxiliary data and shutdowns', () async {
      final page = await moonraker.jobHistory(limit: 2, cursor: '2');
      expect(page.nextCursor, isNull);
      expect(page.items.first.status, PrintJobStatus.cancelled);
      expect(page.items.first.filePath, isNull);
      expect(page.items.last.status, PrintJobStatus.failed);
    });

    test('lists enabled webcams with their services', () async {
      final webcams = await moonraker.webcams();
      expect(webcams.map((w) => w.name), ['Nozzle', 'Chamber']);
      expect(webcams.first.service, WebcamService.webrtcCameraStreamer);
      expect(webcams.first.rotation, 180);
      expect(webcams.last.service.isMjpeg, isTrue);
      expect(webcams.last.flipHorizontal, isTrue);
    });

    test('reads a paused job queue', () async {
      final queue = await moonraker.jobQueue();
      expect(queue.state, MoonrakerQueueState.paused);
      expect(queue.jobs.map((j) => j.path), [
        'voron_cube.bgcode',
        'calibration/flow_cube.gcode',
      ]);
    });
  });

  test('sends the API key', () async {
    late http.Request sent;
    final moonraker = MoonrakerClient(
      connection.copyWith(authKind: PrintServerAuthKind.apiKey),
      const PrintServerCredentials(apiKey: 'moon-key'),
      httpClient: MockClient((request) async {
        sent = request;
        return json({
          'result': {'klippy_connected': false, 'moonraker_version': 'v0.9'},
        });
      }),
    );
    addTearDown(moonraker.close);
    await moonraker.testConnection();
    expect(sent.headers['x-api-key'], 'moon-key');
  });

  test('reports Klipper offline when the host is not connected', () async {
    final moonraker = MoonrakerClient(
      connection,
      PrintServerCredentials.none,
      httpClient: MockClient(
        (_) async => json({
          'error': {'code': 503, 'message': 'Klippy Host not connected'},
        }, 503),
      ),
    );
    addTearDown(moonraker.close);
    expect((await moonraker.printers()).single.state, PrinterState.offline);
    expect((await moonraker.status()).state, PrinterState.offline);
  });

  group('JWT login', () {
    test('logs in on 401 and refreshes an expired token', () async {
      final requests = <String>[];
      final changed = <AuthTokens?>[];
      var accessToken = 'none';
      final moonraker = MoonrakerClient(
        connection.copyWith(
          authKind: PrintServerAuthKind.login,
          username: 'maker',
        ),
        const PrintServerCredentials(password: 'secret-password'),
        onTokensChanged: changed.add,
        httpClient: MockClient((request) async {
          requests.add('${request.method} ${request.url.path}');
          switch (request.url.path) {
            case '/access/login':
              expect(jsonDecode(request.body), {
                'username': 'maker',
                'password': 'secret-password',
                'source': 'moonraker',
              });
              accessToken = 'jwt-1';
              return json({
                'result': {'token': 'jwt-1', 'refresh_token': 'refresh-1'},
              });
            case '/access/refresh_jwt':
              expect(jsonDecode(request.body), {'refresh_token': 'refresh-1'});
              accessToken = 'jwt-2';
              return json({
                'result': {'token': 'jwt-2'},
              });
          }
          final auth = request.headers['authorization'];
          if (auth != 'Bearer $accessToken') {
            return json({
              'error': {'code': 401, 'message': 'Unauthorized'},
            }, 401);
          }
          return json({
            'result': {'klippy_connected': false, 'moonraker_version': 'v0.9'},
          });
        }),
      );
      addTearDown(moonraker.close);

      await moonraker.testConnection();
      expect(requests, [
        'GET /server/info',
        'POST /access/login',
        'GET /server/info',
      ]);

      accessToken = 'expired';
      requests.clear();
      await moonraker.testConnection();
      expect(requests, [
        'GET /server/info',
        'POST /access/refresh_jwt',
        'GET /server/info',
      ]);
      expect(changed.map((t) => t?.accessToken), ['jwt-1', 'jwt-2']);
      expect(changed.last!.refreshToken, 'refresh-1');
    });

    test('reports rejected credentials as unauthorized', () async {
      final moonraker = MoonrakerClient(
        connection.copyWith(
          authKind: PrintServerAuthKind.login,
          username: 'maker',
        ),
        const PrintServerCredentials(password: 'wrong'),
        httpClient: MockClient(
          (_) async => json({
            'error': {'code': 401, 'message': 'Unauthorized'},
          }, 401),
        ),
      );
      addTearDown(moonraker.close);
      await expectLater(
        moonraker.testConnection(),
        throwsPrintServerException(PrintServerErrorKind.unauthorized),
      );
    });
  });
}
