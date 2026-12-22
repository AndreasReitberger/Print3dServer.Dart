import 'dart:convert';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    show ReconnectPolicy;
import 'package:ar_rest_api_client/testing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_moonraker/print3d_server_moonraker.dart';
import 'package:test/test.dart';

/// Answers are shaped after the Moonraker documentation
/// (docs/external_api/printer.md and server.md), not recorded from a device.
void main() {
  final connection = ServerConnection(
    id: 'voron',
    type: PrintServerType.moonraker,
    name: 'Voron 2.4',
    baseUri: Uri.parse('http://printer.local:7125/'),
  );
  late List<http.Request> requests;
  late Map<String, Object?> answers;
  late FakeWebSocketServer server;

  setUp(() {
    requests = [];
    answers = {};
    server = FakeWebSocketServer();
  });

  MoonrakerClient client() => MoonrakerClient(
    connection,
    PrintServerCredentials.none,
    webSocketConnector: server.connect,
    httpClient: MockClient((request) async {
      requests.add(request);
      return http.Response(
        jsonEncode({'result': answers[request.url.path] ?? 'ok'}),
        200,
        headers: {'content-type': 'application/json'},
      );
    }),
  );

  /// Scripts sent to `printer/gcode/script`.
  List<String> scripts() => [
    for (final r in requests)
      if (r.url.path == '/printer/gcode/script')
        (jsonDecode(r.body) as Map<String, dynamic>)['script'] as String,
  ];

  test('stops and restarts Klipper', () async {
    final moonraker = client();
    await moonraker.emergencyStop();
    await moonraker.hostRestart();
    await moonraker.firmwareRestart();
    expect(requests.map((r) => '${r.method} ${r.url.path}'), [
      'POST /printer/emergency_stop',
      'POST /printer/restart',
      'POST /printer/firmware_restart',
    ]);
  });

  test('homes all or some axes', () async {
    final moonraker = client();
    await moonraker.home();
    await moonraker.home({KlipperAxis.z, KlipperAxis.x});
    expect(scripts(), ['G28', 'G28 X Z']);
  });

  test('moves the toolhead inside a saved G-code state', () async {
    final moonraker = client();
    await moonraker.moveToolhead(x: 10, z: -0.5, feedrate: 100);
    await moonraker.moveToolhead(e: 5, feedrate: 5, relative: false);
    expect(scripts(), [
      [
        'SAVE_GCODE_STATE NAME=print3d_move',
        'G91',
        'G1 X10 Z-0.5 F6000',
        'RESTORE_GCODE_STATE NAME=print3d_move',
      ].join('\n'),
      [
        'SAVE_GCODE_STATE NAME=print3d_move',
        'G90',
        'M83',
        'G1 E5 F300',
        'RESTORE_GCODE_STATE NAME=print3d_move',
      ].join('\n'),
    ]);
  });

  test('rejects moves without axis or with bad values', () {
    final moonraker = client();
    expect(moonraker.moveToolhead, throwsArgumentError);
    expect(() => moonraker.moveToolhead(x: double.nan), throwsArgumentError);
    expect(
      () => moonraker.moveToolhead(x: 1, feedrate: 0),
      throwsArgumentError,
    );
    expect(requests, isEmpty);
  });

  test('sets speed, flow and generic fans', () async {
    final moonraker = client();
    await moonraker.setSpeedFactor(1.5);
    await moonraker.setFlowFactor(0.95);
    await moonraker.setFan('fan_generic exhaust', 0.4);
    expect(scripts(), [
      'M220 S150',
      'M221 S95',
      'SET_FAN_SPEED FAN=exhaust SPEED=0.40',
    ]);
    expect(() => moonraker.setSpeedFactor(0), throwsArgumentError);
    expect(() => moonraker.setFan('exhaust', 1.2), throwsArgumentError);
    expect(() => moonraker.setFan('x SPEED=1\nM112', 1), throwsArgumentError);
  });

  test('enables and disables filament sensors', () async {
    final moonraker = client();
    await moonraker.setFilamentSensor(
      'filament_switch_sensor runout',
      enabled: false,
    );
    await moonraker.setFilamentSensor('motion', enabled: true);
    expect(scripts(), [
      'SET_FILAMENT_SENSOR SENSOR=runout ENABLE=0',
      'SET_FILAMENT_SENSOR SENSOR=motion ENABLE=1',
    ]);
    expect(
      () => moonraker.setFilamentSensor('x ENABLE=1\nM112', enabled: true),
      throwsArgumentError,
    );
  });

  test('lists macros with their descriptions', () async {
    answers = {
      '/printer/objects/list': {
        'objects': [
          'gcode_macro PRINT_START',
          'gcode_macro _HELPER',
          'extruder',
        ],
      },
      '/printer/gcode/help': {
        'PRINT_START': 'Start the print',
        '_HELPER': 'G-code macro',
      },
    };
    final macros = await client().macros();
    expect(macros.map((m) => m.name), ['PRINT_START', '_HELPER']);
    expect(macros.first.description, 'Start the print');
    expect(macros.first.isHidden, isFalse);
    expect(macros.last.isHidden, isTrue);
  });

  test('runs macros with validated parameters', () async {
    final moonraker = client();
    await moonraker.runMacro('print_start', {
      'bed': 60,
      'material': 'PLA',
      'note': 'two words',
    });
    expect(scripts(), ['PRINT_START BED=60 MATERIAL=PLA NOTE="two words"']);
    expect(() => moonraker.runMacro('A B'), throwsArgumentError);
    expect(
      () => moonraker.runMacro('START', {'X': '1\nM112'}),
      throwsArgumentError,
    );
    expect(
      () => moonraker.runMacro('START', {'X': 'a"b'}),
      throwsArgumentError,
    );
    expect(
      () => moonraker.runMacro('START', {'X=1 Y': 2}),
      throwsArgumentError,
    );
  });

  test('reads the G-code store', () async {
    answers = {
      '/server/gcode_store': {
        'gcode_store': [
          {
            'message': 'FIRMWARE_RESTART',
            'time': 1615832299.5,
            'type': 'command',
          },
          {
            'message': '// Klipper state: Ready',
            'time': 1615832309.25,
            'type': 'response',
          },
        ],
      },
    };
    final lines = await client().gcodeStore(count: 2);
    expect(requests.single.url.queryParameters, {'count': '2'});
    expect(lines.first.type, KlipperGcodeLineType.command);
    expect(lines.first.message, 'FIRMWARE_RESTART');
    expect(
      lines.first.time,
      DateTime.fromMillisecondsSinceEpoch(1615832299500, isUtc: true),
    );
    expect(lines.last.type, KlipperGcodeLineType.response);
  });

  test('queries the endstops', () async {
    answers = {
      '/printer/query_endstops/status': {
        'x': 'TRIGGERED',
        'y': 'open',
        'z': 'open',
      },
    };
    expect(await client().queryEndstops(), {'x': true, 'y': false, 'z': false});
  });

  test('streams G-code responses of a session', () async {
    final moonraker = client();
    final session = moonraker.session(
      reconnect: ReconnectPolicy(baseDelay: Duration.zero, jitter: 0),
    );
    final responses = moonraker.gcodeResponses(session).take(2).toList();
    final connected = server.onConnection.first;
    final connecting = session.connect();
    final socket = await connected;
    await pumpEventQueue();
    final identify = socket.sentJson.single! as Map<String, dynamic>;
    socket.push({
      'jsonrpc': '2.0',
      'result': {'connection_id': 1},
      'id': identify['id'],
    });
    await connecting;
    for (final message in ['ok', '// probe at 10,10 is z=0.1']) {
      socket.push({
        'jsonrpc': '2.0',
        'method': 'notify_gcode_response',
        'params': [message],
      });
    }
    expect(await responses, ['ok', '// probe at 10,10 is z=0.1']);
    await session.close();
  });
}
