import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_moonraker/print3d_server_moonraker.dart';
import 'package:test/test.dart';

void main() {
  final connection = ServerConnection(
    id: 'voron',
    type: PrintServerType.moonraker,
    name: 'Voron 2.4',
    baseUri: Uri.parse('http://printer.local'),
  );

  MoonrakerClient client(Map<String, Object> answers) => MoonrakerClient(
    connection,
    PrintServerCredentials.none,
    httpClient: MockClient((request) async {
      final answer = answers[request.url.path];
      if (answer == null) fail('unexpected request ${request.url}');
      return answer is int
          ? http.Response(
              jsonEncode({
                'error': {'code': answer, 'message': 'Klippy not connected'},
              }),
              answer,
              headers: {'content-type': 'application/json'},
            )
          : http.Response(
              jsonEncode({'result': answer}),
              200,
              headers: {'content-type': 'application/json'},
            );
    }),
  );

  test('maps state names', () {
    expect(KlippyState.fromName('ready'), KlippyState.ready);
    expect(KlippyState.fromName('shutdown').isFailure, isTrue);
    expect(KlippyState.fromName('error').isFailure, isTrue);
    expect(KlippyState.fromName('startup').isFailure, isFalse);
    expect(KlippyState.fromName('something'), KlippyState.unknown);
    expect(KlippyState.fromName(null), KlippyState.unknown);
  });

  test('reads state and message', () async {
    final status = await client({
      '/server/info': {'klippy_connected': true, 'klippy_state': 'shutdown'},
      '/printer/info': {
        'state': 'shutdown',
        'state_message': 'Lost communication with MCU',
      },
    }).klippyStatus();
    expect(status.state, KlippyState.shutdown);
    expect(status.message, 'Lost communication with MCU');
  });

  test('reports disconnected without asking Klipper', () async {
    final status = await client({
      '/server/info': {
        'klippy_connected': false,
        'klippy_state': 'disconnected',
      },
    }).klippyStatus();
    expect(status.state, KlippyState.disconnected);
    expect(status.message, isNull);
  });

  test('keeps the server state when printer/info is unavailable', () async {
    final status = await client({
      '/server/info': {'klippy_connected': true, 'klippy_state': 'startup'},
      '/printer/info': 503,
    }).klippyStatus();
    expect(status.state, KlippyState.startup);
  });

  test('status reports a Klipper shutdown as error', () async {
    final status = await client({
      '/printer/objects/list': {
        'objects': ['webhooks', 'print_stats', 'extruder'],
      },
      '/printer/objects/query': {
        'status': {
          'webhooks': {
            'state': 'shutdown',
            'state_message': 'Lost communication with MCU',
          },
          'print_stats': {'state': 'printing', 'message': ''},
          'extruder': {'temperature': 200.0, 'target': 0.0, 'power': 0.25},
        },
      },
    }).status();
    expect(status.state, PrinterState.error);
    expect(status.message, 'Lost communication with MCU');
    expect(status.temperatures.single.power, 0.25);
  });
}
