import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_contract/print3d_server_contract.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_moonraker/print3d_server_moonraker.dart';
import 'package:test/test.dart';

const _objects = [
  'webhooks',
  'configfile',
  'gcode_move',
  'print_stats',
  'virtual_sdcard',
  'display_status',
  'gcode_macro PRINT_START',
  'gcode_macro _HOME_Z',
  'heater_bed',
  'extruder',
  'extruder1',
  'heater_generic chamber',
  'temperature_sensor raspberry_pi',
  'temperature_fan exhaust',
  'fan',
  'fan_generic aux',
  'heater_fan hotend_fan',
  'controller_fan electronics',
  'output_pin caselight',
  'idle_timeout',
  'toolhead',
  'filament_switch_sensor runout',
];

void main() {
  group('KlipperObjects', () {
    final objects = KlipperObjects(_objects);

    test('groups objects by kind', () {
      expect(objects.extruders, ['extruder', 'extruder1']);
      expect(objects.heaterBed, 'heater_bed');
      expect(objects.genericHeaters, ['heater_generic chamber']);
      expect(objects.temperatureSensors, ['temperature_sensor raspberry_pi']);
      expect(objects.temperatureFans, ['temperature_fan exhaust']);
      expect(objects.fans, [
        'fan',
        'fan_generic aux',
        'heater_fan hotend_fan',
        'controller_fan electronics',
      ]);
      expect(objects.filamentSensors, ['filament_switch_sensor runout']);
      expect(objects.outputPins, ['output_pin caselight']);
      expect(objects.macros, ['PRINT_START', '_HOME_Z']);
      expect(objects.temperatureObjects, [
        'extruder',
        'extruder1',
        'heater_bed',
        'heater_generic chamber',
        'temperature_fan exhaust',
        'temperature_sensor raspberry_pi',
      ]);
    });

    test('builds a subscription of existing objects', () {
      final subscription = KlipperObjects(['print_stats', 'extruder', 'fan'])
          .subscription();
      expect(subscription, {
        'print_stats': null,
        'extruder': null,
        'fan': null,
      });
    });

    test('names objects for users', () {
      expect(KlipperObjects.displayName('heater_generic chamber'), 'chamber');
      expect(KlipperObjects.displayName('extruder'), 'extruder');
      expect(KlipperObjects.typeOf('gcode_macro PRINT_START'), 'gcode_macro');
    });
  });

  group('KlipperStatus', () {
    final status = KlipperStatus.fromObjects({
      'webhooks': {'state': 'ready', 'state_message': 'Printer is ready'},
      'print_stats': {
        'filename': 'parts/bracket.gcode',
        'total_duration': 120.5,
        'print_duration': 100.0,
        'filament_used': 812.4,
        'state': 'printing',
        'message': '',
        'info': {'total_layer': 112, 'current_layer': 47},
      },
      'virtual_sdcard': {'progress': 0.4},
      'display_status': {'progress': 0.42, 'message': 'Layer 47'},
      'idle_timeout': {'state': 'Printing'},
      'gcode_move': {'speed_factor': 1.1, 'extrude_factor': 0.95},
      'toolhead': {
        'homed_axes': 'xyz',
        'position': [10, 20.5, 0.2, 100],
        'axis_minimum': [0, 0, -2, 0],
        'axis_maximum': [350, 350, 330, 0],
        'extruder': 'extruder',
        'max_velocity': 300,
        'max_accel': 5000,
      },
      'extruder': {
        'temperature': 239.6,
        'target': 240.0,
        'power': 0.52,
        'can_extrude': true,
      },
      'heater_bed': {'temperature': 99.8, 'target': 100.0, 'power': 0.31},
      'heater_generic chamber': {'temperature': 41.0, 'target': 45.0},
      'temperature_fan exhaust': {
        'temperature': 38.0,
        'target': 40.0,
        'speed': 0.3,
        'rpm': null,
      },
      'temperature_sensor raspberry_pi': {
        'temperature': 52.3,
        'measured_min_temp': 40.1,
        'measured_max_temp': 61.0,
      },
      'fan': {'speed': 1.0, 'rpm': 6200},
      'controller_fan electronics': {'speed': 0.5},
      'filament_switch_sensor runout': {
        'enabled': true,
        'filament_detected': true,
      },
    });

    test('reads the job', () {
      expect(status.klippyState, 'ready');
      expect(status.klippyMessage, 'Printer is ready');
      expect(status.printState, 'printing');
      expect(status.fileName, 'parts/bracket.gcode');
      expect(status.printDuration, const Duration(seconds: 100));
      expect(status.totalDuration, const Duration(milliseconds: 120500));
      expect(status.filamentUsedMm, 812.4);
      expect(status.message, isNull, reason: 'empty strings become null');
      expect(status.currentLayer, 47);
      expect(status.totalLayers, 112);
      expect(status.progress, 0.42);
      expect(status.displayMessage, 'Layer 47');
      expect(status.idleState, 'Printing');
      expect(status.speedFactor, 1.1);
      expect(status.extrudeFactor, 0.95);
    });

    test('reads the toolhead', () {
      final toolhead = status.toolhead!;
      expect(toolhead.position, [10.0, 20.5, 0.2, 100.0]);
      expect(toolhead.axisMaximum, [350.0, 350.0, 330.0, 0.0]);
      expect(toolhead.activeExtruder, 'extruder');
      expect(toolhead.maxAccel, 5000.0);
      expect(toolhead.isHomed('XY'), isTrue);
      expect(const KlipperToolhead(homedAxes: 'xy').isHomed('z'), isFalse);
    });

    test('reads heaters, sensors, fans and filament sensors', () {
      expect(
        {for (final h in status.heaters) h.object: h.kind},
        {
          'extruder': KlipperHeaterKind.extruder,
          'heater_bed': KlipperHeaterKind.bed,
          'heater_generic chamber': KlipperHeaterKind.generic,
          'temperature_fan exhaust': KlipperHeaterKind.temperatureFan,
        },
      );
      final chamber = status.heaters[2];
      expect(chamber.name, 'chamber');
      expect(chamber.temperature, 41.0);
      expect(chamber.target, 45.0);
      expect(status.heaters.first.power, 0.52);
      expect(status.heaters.first.canExtrude, isTrue);
      expect(chamber.canExtrude, isNull, reason: 'only extruders');

      final [sensor] = status.temperatureSensors;
      expect(sensor.name, 'raspberry_pi');
      expect(sensor.temperature, 52.3);
      expect(sensor.measuredMax, 61.0);

      expect(status.fans.map((f) => f.object), [
        'temperature_fan exhaust',
        'fan',
        'controller_fan electronics',
      ]);
      final partFan = status.fans[1];
      expect(partFan.rpm, 6200);
      expect(partFan.isControllable, isTrue);
      expect(status.fans.last.isControllable, isFalse);

      final [runout] = status.filamentSensors;
      expect(runout.name, 'runout');
      expect(runout.filamentDetected, isTrue);
    });

    test('falls back to the virtual SD card progress', () {
      final fallback = KlipperStatus.fromObjects({
        'virtual_sdcard': {'progress': 0.25},
      });
      expect(fallback.progress, 0.25);
      expect(fallback.toolhead, isNull);
      expect(fallback.heaters, isEmpty);
    });
  });

  group('MoonrakerClient', () {
    final connection = ServerConnection(
      id: 'voron',
      type: PrintServerType.moonraker,
      name: 'Voron 2.4',
      baseUri: Uri.parse('http://printer.local'),
    );
    late List<Uri> requests;

    MoonrakerClient client(Object? Function(Uri url) answer) => MoonrakerClient(
      connection,
      PrintServerCredentials.none,
      httpClient: MockClient((request) async {
        requests.add(request.url);
        final body = answer(request.url);
        return body is int
            ? http.Response(
                jsonEncode({
                  'error': {'code': body, 'message': 'Klippy not ready'},
                }),
                body,
                headers: {'content-type': 'application/json'},
              )
            : http.Response(
                jsonEncode({'result': body}),
                200,
                headers: {'content-type': 'application/json'},
              );
      }),
    );

    setUp(() => requests = []);

    test('reads heater limits from the configuration', () async {
      final moonraker = client(
        (_) => {
          'status': {
            'configfile': {
              'settings': {
                'extruder': {
                  'min_temp': 0,
                  'max_temp': 280.0,
                  'min_extrude_temp': 190,
                },
                'extruder1': {'min_temp': 5, 'max_temp': 250},
                'heater_bed': {
                  'min_temp': 0,
                  'max_temp': 120,
                  'min_extrude_temp': 170,
                },
                'heater_generic chamber': {'min_temp': 0, 'max_temp': 70},
                'temperature_fan mcu': {'min_temp': 0, 'max_temp': 90},
                'temperature_sensor raspberry_pi': {
                  'min_temp': 0,
                  'max_temp': 100,
                },
                'printer': {'kinematics': 'corexy'},
                'extruder2': {'max_temp': 300},
              },
            },
          },
        },
      );
      final limits = await moonraker.heaterLimits();
      expect(
        {
          for (final MapEntry(:key, :value) in limits.entries)
            key: (value.min, value.max),
        },
        {
          'extruder': (0, 280),
          'extruder1': (5, 250),
          'heater_bed': (0, 120),
          'heater_generic chamber': (0, 70),
          'temperature_fan mcu': (0, 90),
        },
      );
      expect(requests.single.path, '/printer/objects/query');
      expect(requests.single.queryParameters, {'configfile': 'settings'});
      final extruder1 = limits['extruder1']!;
      expect(extruder1.accepts(0), isTrue);
      expect(extruder1.accepts(3), isFalse);
      expect(extruder1.accepts(250), isTrue);
      expect(extruder1.accepts(251), isFalse);
      expect(limits['extruder']!.minExtrude, 190);
      expect(extruder1.minExtrude, isNull, reason: 'not configured');
      expect(limits['heater_bed']!.minExtrude, isNull, reason: 'no extruder');
    });

    test('heater limits are empty without settings', () async {
      expect(
        await client((_) => {'status': <String, dynamic>{}}).heaterLimits(),
        isEmpty,
      );
      expect(KlipperHeaterLimits.fromSettings(null), isEmpty);
    });

    test('lists printer objects', () async {
      final moonraker = client((_) => {'objects': _objects});
      final objects = await moonraker.printerObjects();
      expect(objects.macros, ['PRINT_START', '_HOME_Z']);
      expect(requests.single.path, '/printer/objects/list');
    });

    test('reads all temperatures in status and lists only once', () async {
      final moonraker = client(
        (url) => url.path == '/printer/objects/list'
            ? {'objects': _objects}
            : {
                'status': {
                  'print_stats': {'state': 'standby'},
                  'extruder': {'temperature': 25.0, 'target': 0.0},
                  'temperature_sensor raspberry_pi': {'temperature': 52.3},
                },
              },
      );
      final status = await moonraker.status();
      expect(status.temperatures.map((t) => t.sensor), [
        'extruder',
        'temperature_sensor raspberry_pi',
      ]);
      expect(requests.last.queryParameters.keys, [
        'webhooks',
        'print_stats',
        'display_status',
        'extruder',
        'extruder1',
        'heater_bed',
        'heater_generic chamber',
        'temperature_fan exhaust',
        'temperature_sensor raspberry_pi',
      ]);
      await moonraker.status();
      expect(
        requests.where((r) => r.path == '/printer/objects/list'),
        hasLength(1),
      );
    });

    test('reports offline while Klipper is not ready', () async {
      final moonraker = client((_) => 503);
      expect((await moonraker.status()).state, PrinterState.offline);
      await expectLater(
        moonraker.klipperStatus(),
        throwsA(isPrintServerException(PrintServerErrorKind.server)),
      );
    });

    test('reads the typed Klipper status', () async {
      final moonraker = client(
        (url) => url.path == '/printer/objects/list'
            ? {'objects': _objects}
            : {
                'status': {
                  'webhooks': {'state': 'shutdown', 'state_message': 'MCU'},
                  'fan_generic aux': {'speed': 0.2},
                },
              },
      );
      final status = await moonraker.klipperStatus();
      expect(status.klippyState, 'shutdown');
      expect(status.klippyMessage, 'MCU');
      expect(status.fans.single.name, 'aux');
      expect(
        requests.last.queryParameters.keys,
        containsAll(['webhooks', 'toolhead', 'fan_generic aux']),
      );
      expect(
        requests.last.queryParameters.keys,
        isNot(contains('gcode_macro PRINT_START')),
      );
    });
  });
}
