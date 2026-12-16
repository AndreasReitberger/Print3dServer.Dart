import 'dart:convert';

import 'package:ar_rest_api_client/testing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_contract/print3d_server_contract.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_octoprint/print3d_server_octoprint.dart';
import 'package:print3d_server_octoprint/src/octoprint_parsing.dart';
import 'package:test/test.dart';

void main() {
  runPrintServerContract(
    type: PrintServerType.octoprint,
    create: (setup) => OctoPrintClient(
      setup.connection,
      setup.credentials,
      httpClient: setup.httpClient,
      timeout: setup.timeout,
      retry: setup.retry,
    ),
    fixturesDirectory: 'test/fixtures/octoprint',
    versions: const {
      '1.10': ContractExpectations(
        serverVersion: '1.10.3',
        printerIds: [octoPrintPrinterId],
        minFiles: 2,
        metadataPath: 'parts/bracket.gcode',
        downloadPath: 'parts/bracket.gcode',
      ),
    },
  );

  final connection = ServerConnection(
    id: 'octopi',
    type: PrintServerType.octoprint,
    name: 'Prusa MK3S',
    baseUri: Uri.parse('http://printer.local/octoprint/'),
    authKind: PrintServerAuthKind.apiKey,
  );

  http.Response json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );

  OctoPrintClient client(
    Future<http.Response> Function(http.Request request) handler, {
    String? apiKey = 'octo-key',
  }) {
    final client = OctoPrintClient(
      connection,
      PrintServerCredentials(apiKey: apiKey),
      httpClient: MockClient(handler),
    );
    addTearDown(client.close);
    return client;
  }

  group('OctoPrintClient', () {
    test('sends the API key and keeps the base path', () async {
      late http.Request sent;
      final octo = client((request) async {
        sent = request;
        return json({'name': 'maker'});
      });
      await expectLater(octo.testConnection(), completes);
      expect(sent.headers['x-api-key'], 'octo-key');
      expect(sent.url.path, '/octoprint/api/currentuser');
    });

    test('reports an anonymous user as not authenticated', () async {
      final octo = client(
        (request) async => request.url.path.endsWith('version')
            ? json({'api': '0.1', 'server': '1.10.3', 'text': 'OctoPrint'})
            : json({'name': null, 'permissions': <String>[]}),
        apiKey: null,
      );
      final info = await octo.testConnection();
      expect(info.authenticated, isFalse);
      expect(info.apiVersion, '0.1');
    });

    test('parses files, folders, metadata and status', () async {
      final octo = OctoPrintClient(
        connection.copyWith(baseUri: Uri.parse('http://printer.local')),
        const PrintServerCredentials(apiKey: 'octo-key'),
        httpClient: FixtureClient.fromDirectory('test/fixtures/octoprint/1.10'),
      );
      addTearDown(octo.close);

      final files = await octo.files();
      expect(files.map((f) => f.path), ['benchy.gcode', 'parts/bracket.gcode']);
      final bracket = files.last;
      expect(bracket.group, 'parts');
      expect(bracket.modified, DateTime.utc(2026, 11, 30, 18, 4));

      final metadata = (await octo.fileMetadata(bracket))!;
      expect(metadata.estimatedPrintTime, const Duration(seconds: 5421));
      expect(metadata.totalLengthMm, 6231.5);
      expect(metadata.filament.single.volumeCm3, 14.98);
      expect(metadata.objectHeightMm, 22.4);
      expect(
        metadata.thumbnails.single.path,
        startsWith('plugin/prusaslicerthumbnails/'),
      );

      final status = await octo.status();
      expect(status.state, PrinterState.printing);
      expect(status.fileName, 'bracket.gcode');
      expect(status.progress, closeTo(0.4237, 1e-9));
      expect(status.remaining, const Duration(seconds: 3124));
      expect(
        status.temperatures.map((t) => t.sensor),
        containsAll(['tool0', 'bed']),
      );
    });

    test('reports a disconnected printer as offline', () async {
      final octo = client(
        (request) async => request.url.path.endsWith('printer')
            ? http.Response('Printer is not operational', 409)
            : json({
                'job': {'file': <String, dynamic>{}},
                'progress': {'completion': null},
                'state': 'Offline',
              }),
      );
      expect((await octo.printers()).single.state, PrinterState.offline);
      final status = await octo.status();
      expect(status.state, PrinterState.offline);
      expect(status.progress, isNull);
      expect(status.temperatures, isEmpty);
    });

    test('maps printer flags', () {
      PrinterState state(Map<String, bool> flags) => OctoPrintParsing.state({
        'state': {'flags': flags},
      });
      expect(state({'operational': true, 'ready': true}), PrinterState.idle);
      expect(state({'printing': true}), PrinterState.printing);
      expect(state({'pausing': true}), PrinterState.paused);
      expect(state({'closedOrError': true}), PrinterState.error);
      expect(state({}), PrinterState.unknown);
    });

    test('reports the state text of an error', () {
      final status = OctoPrintParsing.status({
        'state': {
          'text': 'Error: Printer halted. kill() called!',
          'flags': {'error': true},
        },
      }, const {});
      expect(status.state, PrinterState.error);
      expect(status.message, 'Error: Printer halted. kill() called!');
      final idle = OctoPrintParsing.status({
        'state': {
          'text': 'Operational',
          'flags': {'operational': true},
        },
      }, const {});
      expect(idle.message, isNull);
    });

    test('encodes file paths', () async {
      late Uri url;
      final octo = client((request) async {
        url = request.url;
        return http.Response('G28', 200);
      });
      await octo.download(
        const RemoteFile(path: 'my parts/a#1.gcode', name: 'a#1.gcode'),
      );
      expect(
        url.path,
        '/octoprint/downloads/files/local/my%20parts/a%231.gcode',
      );
    });
  });

  group('OctoPrintAppKeys', () {
    test('probes support', () async {
      final keys = OctoPrintAppKeys(
        Uri.parse('http://printer.local'),
        httpClient: MockClient((_) async => http.Response('', 204)),
      );
      addTearDown(keys.close);
      expect(await keys.isSupported(), isTrue);
    });

    test('polls until the key is approved', () async {
      final requests = <http.Request>[];
      var polls = 0;
      final keys = OctoPrintAppKeys(
        Uri.parse('http://printer.local'),
        httpClient: MockClient((request) async {
          requests.add(request);
          if (request.method == 'POST') {
            return json({'app_token': 'tok-1'}, 201);
          }
          return ++polls < 3
              ? http.Response('', 202)
              : json({'api_key': 'approved-key'});
        }),
      );
      addTearDown(keys.close);

      final key = await keys.requestKey(
        '3D Print Cost Calculator',
        user: 'maker',
        pollInterval: Duration.zero,
      );
      expect(key, 'approved-key');
      expect(jsonDecode(requests.first.body), {
        'app': '3D Print Cost Calculator',
        'user': 'maker',
      });
      expect(requests.last.url.path, '/plugin/appkeys/request/tok-1');
      expect(polls, 3);
    });

    test('reports a denied request', () async {
      final keys = OctoPrintAppKeys(
        Uri.parse('http://printer.local'),
        httpClient: MockClient(
          (request) async => request.method == 'POST'
              ? json({'app_token': 'tok-2'}, 201)
              : http.Response('', 404),
        ),
      );
      addTearDown(keys.close);
      await expectLater(
        keys.requestKey('App', pollInterval: Duration.zero),
        throwsPrintServerException(PrintServerErrorKind.forbidden),
      );
    });
  });
}
