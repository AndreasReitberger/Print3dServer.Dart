import 'dart:convert';

import 'package:ar_rest_api_client/testing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_contract/print3d_server_contract.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_prusaconnect/print3d_server_prusaconnect.dart';
import 'package:print3d_server_prusaconnect/src/prusaconnect_parsing.dart';
import 'package:test/test.dart';

const _fixtures = 'test/fixtures/prusaconnect/0.1';
const _coreOne = '13af3055-189b-41c9-abb8-44f1cc29e267';
const _xl = '3707e8db-016a-4c46-afb1-92552f8c8f18';
const _mk4s = 'c991b641-0be6-4c5a-a39e-57dfaae2a26b';
const _mmu = 'local/parts/cube10-mmu3.bgcode';

void main() {
  runPrintServerContract(
    type: PrintServerType.prusaConnect,
    create: (setup) => PrusaConnectClient(
      setup.connection,
      setup.credentials,
      httpClient: setup.httpClient,
      timeout: setup.timeout,
      retry: setup.retry,
    ),
    fixturesDirectory: 'test/fixtures/prusaconnect',
    versions: const {
      '0.1': ContractExpectations(
        serverVersion: '0.1.0-beta.4',
        printerIds: [_coreOne, _xl, _mk4s],
        minFiles: 3,
        metadataPath: _mmu,
        downloadPath: 'local/cube10.bgcode',
        jobCount: 4,
      ),
    },
  );

  final connection = ServerConnection(
    id: 'farm',
    type: PrintServerType.prusaConnect,
    name: 'Farm',
    baseUri: Uri.parse('http://printer.local:8080'),
    authKind: PrintServerAuthKind.apiKey,
  );
  const credentials = PrintServerCredentials(token: 'paired-token-1f2e');

  group('with fixtures', () {
    late FixtureClient fixtures;
    late PrusaConnectClient prusa;

    setUp(() {
      fixtures = FixtureClient.fromDirectory(_fixtures);
      prusa = PrusaConnectClient(connection, credentials, httpClient: fixtures);
    });

    tearDown(() async {
      await prusa.close();
      expect(fixtures.unmatched, isEmpty);
    });

    test('sends the credential as bearer token', () async {
      final info = await prusa.testConnection();
      expect(info.name, 'Prusa Connect');
      expect(info.version, '0.1.0-beta.4');
      expect(
        fixtures.requests.first.headers['authorization'],
        'Bearer paired-token-1f2e',
      );
    });

    test('printers are the devices with their state', () async {
      final printers = await prusa.printers();
      expect(printers.map((p) => p.name), [
        'CoreOne DEMO-01',
        'Klipper DEMO-06',
        'MK4S DEMO-02',
        'XL DEMO-03',
      ]);
      expect(printers.map((p) => p.state), [
        PrinterState.printing,
        PrinterState.idle,
        // ATTENTION: a dialog on the display waits for a person.
        PrinterState.paused,
        PrinterState.printing,
      ]);
    });

    test('files are the print files of the server storages', () async {
      final files = await prusa.files();
      expect(files.map((f) => f.path), [
        'local/cube10.bgcode',
        'local/parts/cube10-mmu3.bgcode',
        'local/parts/bracket.bgcode',
      ]);
      final mmu = files[1];
      expect(mmu.name, 'cube10-mmu3.bgcode');
      expect(mmu.group, 'parts');
      expect(mmu.serverId, 'local');
      expect(mmu.size, 15512);
      expect(files.first.group, isNull);
    });

    test('metadata lists the filament per tool', () async {
      final file = (await prusa.files()).firstWhere((f) => f.path == _mmu);
      final metadata = (await prusa.fileMetadata(file))!;
      expect(metadata.estimatedPrintTime, const Duration(seconds: 712));
      expect(metadata.layerHeightMm, 0.3);
      expect(metadata.nozzleDiameterMm, 0.4);
      expect(metadata.objectHeightMm, 9.9);
      expect(metadata.filament.map((f) => (f.tool, f.type)), [
        (0, 'PLA'),
        (1, 'PETG'),
      ]);
      expect(metadata.totalWeightG, closeTo(0.75, 1e-9));
      expect(metadata.totalLengthMm, closeTo(249.65, 1e-9));
      expect(metadata.thumbnails, isEmpty);
    });

    test('job history reads filament and print time of ended prints', () async {
      final first = await prusa.jobHistory(limit: 2);
      expect(first.items.map((j) => j.status), [
        PrintJobStatus.inProgress,
        PrintJobStatus.inProgress,
      ]);
      expect(first.items.map((j) => j.printerId), [_xl, _coreOne]);
      expect(first.nextCursor, isNotNull);

      final second = await prusa.jobHistory(limit: 2, cursor: first.nextCursor);
      expect(second.nextCursor, isNull);
      final benchy = second.items.first;
      expect(benchy.fileName, 'benchy.bgcode');
      expect(benchy.filePath, 'usb/benchy.bgcode');
      expect(benchy.status, PrintJobStatus.completed);
      expect(benchy.printDuration, const Duration(seconds: 13453));
      expect(benchy.filament.single.lengthMm, closeTo(10762.44, 0.01));
      expect(
        benchy.totalDuration,
        benchy.endedAt!.difference(benchy.startedAt!),
      );
      expect(second.items[1].printDuration, const Duration(seconds: 2375));
    });

    test('since ends the history at the first older print', () async {
      final page = await prusa.jobHistory(
        limit: 2,
        since: DateTime.utc(2026, 12, 17, 11, 46),
      );
      expect(page.items.single.printerId, _xl);
      expect(page.nextCursor, isNull);
    });

    test('status reads job, times and temperatures', () async {
      final status = await prusa.status(printerId: _coreOne);
      expect(status.state, PrinterState.printing);
      expect(status.fileName, 'tangle.bgcode');
      expect(status.progress, closeTo(0.39, 1e-9));
      expect(status.printDuration, const Duration(seconds: 159));
      expect(status.remaining, const Duration(seconds: 248));
      expect(status.temperatures.map((t) => (t.sensor, t.actual, t.target)), [
        ('nozzle', 215.0, 215.0),
        ('bed', 60.0, 60.0),
      ]);
    });

    test('status names the nozzles of a multi-tool printer', () async {
      final status = await prusa.status(printerId: _xl);
      expect(status.temperatures.map((t) => t.sensor), [
        'nozzle0',
        'nozzle1',
        'nozzle2',
        'nozzle3',
        'nozzle4',
        'bed',
      ]);
    });

    test('status without printer id reads the first printer', () async {
      final status = await prusa.status();
      expect(status.printerId, _coreOne);
    });

    test('watch polls the device', () async {
      final polling = PrusaConnectClient(
        connection,
        credentials,
        httpClient: fixtures,
        pollInterval: const Duration(milliseconds: 1),
      );
      addTearDown(polling.close);
      final updates = await polling.watch(printerId: _coreOne).take(2).toList();
      expect(updates.map((s) => s.printerId), [_coreOne, _coreOne]);
    });
  });

  group('without fixtures', () {
    PrusaConnectClient clientFor(
      http.Client httpClient, {
      PrintServerCredentials credentials = credentials,
      PrintServerAuthKind authKind = PrintServerAuthKind.apiKey,
    }) {
      final client = PrusaConnectClient(
        ServerConnection(
          id: 'farm',
          type: PrintServerType.prusaConnect,
          name: 'Farm',
          baseUri: Uri.parse('http://printer.local:8080'),
          authKind: authKind,
        ),
        credentials,
        httpClient: httpClient,
      );
      addTearDown(client.close);
      return client;
    }

    http.Response json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json'},
    );

    test('a pasted credential in apiKey is sent as bearer token', () async {
      final headers = <String?>[];
      final client = clientFor(
        MockClient((request) async {
          headers.add(request.headers['authorization']);
          return json({
            'principal': 'user:x',
            'version': '0.1.0',
            'title': 'x',
          });
        }),
        credentials: const PrintServerCredentials(apiKey: 'pasted-7a1c'),
      );
      await client.testConnection();
      expect(headers, everyElement('Bearer pasted-7a1c'));
    });

    test('auth kind none sends no credential', () async {
      final headers = <String?>[];
      final client = clientFor(
        MockClient((request) async {
          headers.add(request.headers['authorization']);
          return json({'principal': 'user:x', 'version': '0.1.0'});
        }),
        authKind: PrintServerAuthKind.none,
      );
      await client.testConnection();
      expect(headers, everyElement(isNull));
    });

    test('a server without history leaves jobs without filament', () async {
      final client = clientFor(
        MockClient((request) async {
          if (request.url.path == '/api/v1/history/facts') {
            return json({'code': 'core.history/NOT_CONFIGURED'}, 501);
          }
          return json({
            'items': [
              {
                'id': 'job-1',
                'device_id': 'dev-1',
                'display_name': 'clip.bgcode',
                'started': '2026-12-01T10:00:00Z',
                'ended': '2026-12-01T11:00:00Z',
                'outcome': 'cancelled',
              },
            ],
            'cursor': '',
          });
        }),
      );
      final page = await client.jobHistory(printerId: 'dev-1');
      final job = page.items.single;
      expect(job.status, PrintJobStatus.cancelled);
      expect(job.filament, isEmpty);
      expect(job.printDuration, isNull);
      expect(job.totalDuration, const Duration(hours: 1));
      expect(page.nextCursor, isNull);
    });

    test('status of a server without printers is not found', () async {
      final client = clientFor(
        MockClient((_) async => json({'items': <Object>[], 'total': 0})),
      );
      await expectLater(
        client.status(),
        throwsPrintServerException(PrintServerErrorKind.notFound),
      );
    });

    test('files outside a storage are not found', () async {
      final client = clientFor(
        MockClient((request) async => fail('unexpected ${request.url}')),
      );
      await expectLater(
        client.download(const RemoteFile(path: 'cube.gcode', name: 'cube')),
        throwsPrintServerException(PrintServerErrorKind.notFound),
      );
    });
  });

  group('parsing', () {
    test('a device without session is offline', () {
      final printer = PrusaConnectParsing.printer({
        'id': 'dev-1',
        'name': '',
        'serial': 'SN-1',
        'connected': false,
        'state': {'/state': 'PRINTING'},
      });
      expect(printer.name, 'SN-1');
      expect(printer.state, PrinterState.offline);
    });

    test('job status falls back to the machine state', () {
      PrintJobStatus status(String state) => PrusaConnectParsing.jobStatus({
        'ended': '2026-12-01T11:00:00Z',
        'outcome': 'unknown',
        'state': state,
      });
      expect(status('FINISHED'), PrintJobStatus.completed);
      expect(status('STOPPED'), PrintJobStatus.cancelled);
      expect(status('ERROR'), PrintJobStatus.failed);
      expect(status('IDLE'), PrintJobStatus.unknown);
    });

    test('unknown filament in a settled event is left out', () {
      final settled = PrusaConnectParsing.settledJobs([
        {
          'type': prusaConnectJobSettledEvent,
          'payload': {
            'job_id': 'job-1',
            'filament_used_mm': 0,
            'filament_used_known': false,
            'time_printing_s': 60,
            'time_printing_known': true,
          },
        },
      ]);
      expect(settled['job-1']!.filamentMm, isNull);
      expect(settled['job-1']!.printDuration, const Duration(minutes: 1));
    });

    test('metadata without per-tool data uses the totals', () {
      final metadata = PrusaConnectParsing.metadata({
        'print': {
          'estimated_seconds': 110,
          'filament_mm': 133.16,
          'filament_g': 0.4,
          'material': 'PLA',
          'thumbnail_width': 313,
          'thumbnail_height': 173,
        },
      }, thumbnailPath: 'api/v1/storages/local/thumbnail?path=a.bgcode')!;
      expect(metadata.filament.single.type, 'PLA');
      expect(metadata.filament.single.weightG, 0.4);
      final thumbnail = metadata.thumbnails.single;
      expect((thumbnail.width, thumbnail.height), (313, 173));
      expect(thumbnail.path, 'api/v1/storages/local/thumbnail?path=a.bgcode');
    });

    test('an entry without print data has no metadata', () {
      expect(
        PrusaConnectParsing.metadata({'name': 'a.bgcode'}, thumbnailPath: 'x'),
        isNull,
      );
    });
  });
}
