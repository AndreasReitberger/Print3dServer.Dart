import 'dart:convert';

import 'package:ar_rest_api_client/testing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_contract/print3d_server_contract.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_repetier/print3d_server_repetier.dart';
import 'package:test/test.dart';

void main() {
  final connection = ServerConnection(
    id: 'farm',
    type: PrintServerType.repetier,
    name: 'Print farm',
    baseUri: Uri.parse('http://farm.example:3344/'),
  );

  group('manual control', () {
    late List<http.Request> requests;
    late RepetierClient repetier;

    setUp(() {
      requests = [];
      repetier = RepetierClient(
        connection,
        const PrintServerCredentials(apiKey: 'fake-api-key'),
        httpClient: MockClient((request) async {
          requests.add(request);
          return http.Response(
            '{}',
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
    });

    /// Action and decoded data of the POST requests to the printer API.
    List<List<Object?>> commands() => [
      for (final r in requests)
        if (r.method == 'POST')
          [
            r.url.queryParameters['a'],
            jsonDecode(r.url.queryParameters['data']!),
          ],
    ];

    test('stops, homes, moves and selects extruders', () async {
      await repetier.emergencyStop(printerId: 'mk3');
      await repetier.home(printerId: 'mk3');
      await repetier.home(
        axes: {RepetierAxis.z, RepetierAxis.x},
        printerId: 'mk3',
      );
      await repetier.move(x: 10, z: -0.2, speed: 50, printerId: 'mk3');
      await repetier.move(x: 100, y: 100, relative: false, printerId: 'mk3');
      await repetier.selectExtruder(1, printerId: 'mk3');
      expect(commands(), [
        ['emergencyStop', <String, Object?>{}],
        [
          'send',
          {'cmd': 'G28'},
        ],
        [
          'send',
          {'cmd': 'G28 X0 Z0'},
        ],
        [
          'move',
          {'speed': 50.0, 'relative': true, 'x': 10.0, 'z': -0.2},
        ],
        [
          'move',
          {'speed': 100.0, 'relative': false, 'x': 100.0, 'y': 100.0},
        ],
        [
          'send',
          {'cmd': 'T1'},
        ],
      ]);
      expect(requests.every((r) => r.url.path == '/printer/api/mk3'), isTrue);
    });

    test('sets factors, fans and the chamber temperature', () async {
      await repetier.setSpeedFactor(120, printerId: 'mk3');
      await repetier.setFlowFactor(95, printerId: 'mk3');
      await repetier.setFan(1, 0.5, printerId: 'mk3');
      await repetier.setTemperature('chamber', 40, printerId: 'mk3');
      await repetier.setTemperature('chamber1', 35, printerId: 'mk3');
      expect(commands(), [
        [
          'setSpeedMultiply',
          {'speed': 120},
        ],
        [
          'setFlowMultiply',
          {'speed': 95},
        ],
        [
          'setFanSpeed',
          {'speed': 128, 'fanId': 1},
        ],
        [
          'setChamberTemperature',
          {'temperature': 40, 'chamberId': 0},
        ],
        [
          'setChamberTemperature',
          {'temperature': 35, 'chamberId': 1},
        ],
      ]);
    });

    test('rejects invalid values before any request', () {
      expect(() => repetier.move(), throwsArgumentError);
      expect(() => repetier.move(x: double.nan), throwsArgumentError);
      expect(() => repetier.move(x: 1, speed: 0), throwsArgumentError);
      expect(() => repetier.selectExtruder(-1), throwsRangeError);
      expect(() => repetier.setSpeedFactor(0), throwsRangeError);
      expect(() => repetier.setFlowFactor(1001), throwsRangeError);
      expect(() => repetier.setFan(-1, 0.5), throwsRangeError);
      expect(() => repetier.setFan(0, 1.5), throwsArgumentError);
      expect(requests, isEmpty);
    });
  });

  group('printer state', () {
    test('a printer without state is not found', () async {
      final repetier = RepetierClient(
        connection,
        const PrintServerCredentials(apiKey: 'fake-api-key'),
        httpClient: MockClient(
          (request) async => http.Response(
            '{}',
            200,
            headers: {'content-type': 'application/json'},
          ),
        ),
      );
      addTearDown(repetier.close);
      await expectLater(
        repetier.printerState(printerId: 'ender_3'),
        throwsPrintServerException(PrintServerErrorKind.notFound),
      );
    });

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

    test('reads the extended state of a printer', () async {
      final state = await repetier.printerState(printerId: 'prusa_mk4');
      expect(state.x, 112.4);
      expect(state.y, 98.1);
      expect(state.z, 9.6);
      expect(state.homed, RepetierAxis.values.toSet());
      expect(state.activeExtruder, 0);
      expect(state.extruderCount, 1);
      expect(state.speedFactor, 100);
      expect(state.flowFactor, 100);
      expect(state.fans.single.on, isTrue);
      expect(state.fans.single.speed, 1);
      expect(state.layer, 47);
      expect(state.maxLayer, isNull);
      expect(state.powerOn, isTrue);
      expect(state.doorOpen, isFalse);
      expect(state.firmware, 'Prusa-Firmware-Buddy 6.1.3');
    });
  });
}
