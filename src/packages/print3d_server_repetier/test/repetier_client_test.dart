import 'dart:convert';

import 'package:ar_rest_api_client/testing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_contract/print3d_server_contract.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_repetier/print3d_server_repetier.dart';
import 'package:test/test.dart';

void main() {
  runPrintServerContract(
    type: PrintServerType.repetier,
    create: (setup) => RepetierClient(
      setup.connection,
      setup.credentials,
      httpClient: setup.httpClient,
      timeout: setup.timeout,
      retry: setup.retry,
    ),
    fixturesDirectory: 'test/fixtures/repetier',
    versions: const {
      '1.4': ContractExpectations(
        serverVersion: '1.4.18',
        printerIds: ['prusa_mk4', 'ender_3'],
        minFiles: 2,
        metadataPath: 'parts/bracket',
        downloadPath: 'parts/bracket',
        jobCount: 5,
      ),
    },
  );

  final connection = ServerConnection(
    id: 'werkstatt',
    type: PrintServerType.repetier,
    name: 'Werkstatt',
    baseUri: Uri.parse('http://printer.local:3344'),
    authKind: PrintServerAuthKind.apiKey,
  );

  group('with fixtures', () {
    late FixtureClient fixtures;
    late RepetierClient repetier;

    setUp(() {
      fixtures = FixtureClient.fromDirectory('test/fixtures/repetier/1.4');
      repetier = RepetierClient(
        connection,
        const PrintServerCredentials(apiKey: 'rep-key'),
        httpClient: fixtures,
      );
    });

    tearDown(() async {
      await repetier.close();
      expect(fixtures.unmatched, isEmpty);
    });

    test('sends the API key as header, never in the query', () async {
      final info = await repetier.testConnection();
      expect(info.name, 'Werkstatt');
      for (final request in fixtures.requests) {
        expect(request.headers['x-api-key'], 'rep-key');
        expect(request.url.queryParameters.keys, isNot(contains('apikey')));
      }
    });

    test('lists printers with online state', () async {
      final printers = await repetier.printers();
      expect(printers.first.state, PrinterState.printing);
      expect(printers.last.state, PrinterState.offline);
    });

    test('parses models with groups and filament per extruder', () async {
      final files = await repetier.files(printerId: 'prusa_mk4');
      expect(files.map((f) => f.path), ['parts/bracket', 'benchy']);
      final bracket = files.first;
      expect(bracket.serverId, '12');
      expect(bracket.group, 'parts');
      expect(bracket.modified, DateTime.utc(2026, 11, 30, 18, 4));

      final metadata = (await repetier.fileMetadata(bracket))!;
      expect(metadata.estimatedPrintTime!.inSeconds, 5421);
      expect(metadata.filament.single.lengthMm, 6231.5);
      expect(
        metadata.thumbnails.single.path,
        'dyn/render_image?q=models&id=12&slug=prusa_mk4&t=l',
      );
    });

    test('reports status with progress and temperatures', () async {
      final status = await repetier.status(printerId: 'prusa_mk4');
      expect(status.state, PrinterState.printing);
      expect(status.fileName, 'bracket.gcode');
      expect(status.progress, closeTo(0.4237, 1e-9));
      expect(status.remaining!.inSeconds, 3124);
      expect(status.temperatures.map((t) => t.sensor), ['extruder0', 'bed']);
      expect(status.temperatures.first.power, closeTo(120 / 255, 1e-9));
    });

    test('an offline printer needs no state request', () async {
      final status = await repetier.status(printerId: 'ender_3');
      expect(status.state, PrinterState.offline);
      expect(fixtures.requests, hasLength(1));
    });

    test('an unknown printer is not found', () async {
      await expectLater(
        repetier.status(printerId: 'nope'),
        throwsPrintServerException(PrintServerErrorKind.notFound),
      );
    });
  });

  test('maps an error body to unauthorized', () async {
    final repetier = RepetierClient(
      connection,
      const PrintServerCredentials(apiKey: 'wrong'),
      httpClient: MockClient(
        (request) async => http.Response(
          jsonEncode(
            request.url.path == '/printer/info'
                ? {'name': 'Repetier-Server', 'version': '1.4.18'}
                : {'error': 'Authorization required'},
          ),
          200,
          headers: {'content-type': 'application/json'},
        ),
      ),
    );
    addTearDown(repetier.close);
    await expectLater(
      repetier.testConnection(),
      throwsPrintServerException(PrintServerErrorKind.unauthorized),
    );
  });
}
