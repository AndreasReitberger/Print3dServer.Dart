import 'dart:convert';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    show ReconnectPolicy;
import 'package:ar_rest_api_client/testing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_moonraker/print3d_server_moonraker.dart';
import 'package:test/test.dart';

/// Answers are shaped after the Moonraker documentation (database.md,
/// integrations.md, announcements.md, jsonrpc_notifications.md) and the
/// Mainsail/Fluidd models of KlipperRestApiSharp, not recorded from a
/// device.
void main() {
  final connection = ServerConnection(
    id: 'voron',
    type: PrintServerType.moonraker,
    name: 'Voron 2.4',
    baseUri: Uri.parse('http://printer.local:7125/'),
  );
  late List<http.Request> requests;
  late Object? Function(http.Request request) answer;
  late FakeWebSocketServer server;

  setUp(() {
    requests = [];
    answer = (_) => 'ok';
    server = FakeWebSocketServer();
  });

  MoonrakerClient client() => MoonrakerClient(
    connection,
    PrintServerCredentials.none,
    webSocketConnector: server.connect,
    httpClient: MockClient((request) async {
      requests.add(request);
      final result = answer(request);
      if (result == #notFound) {
        return http.Response(
          jsonEncode({
            'error': {'code': 404, 'message': 'Namespace not found'},
          }),
          404,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response(
        jsonEncode({'result': result}),
        200,
        headers: {'content-type': 'application/json'},
      );
    }),
  );

  List<String> scripts() => [
    for (final r in requests)
      if (r.url.path == '/printer/gcode/script')
        (jsonDecode(r.body) as Map<String, dynamic>)['script'] as String,
  ];

  group('temperature presets', () {
    test('reads Mainsail and Fluidd presets', () async {
      answer = (r) => switch (r.url.queryParameters['namespace']) {
        'mainsail' => {
          'namespace': 'mainsail',
          'key': 'presets',
          'value': {
            'presets': {
              'a1b2': {
                'name': 'PLA',
                'gcode': '',
                'values': {
                  'extruder': {'bool': true, 'type': 'heater', 'value': 210},
                  'heater_bed': {'bool': true, 'type': 'heater', 'value': 60},
                  'heater_generic chamber': {
                    'bool': false,
                    'type': 'heater',
                    'value': 40,
                  },
                },
              },
            },
            'cooldownGcode': 'TURN_OFF_HEATERS',
          },
        },
        _ => {
          'namespace': 'fluidd',
          'key': 'uiSettings.dashboard.tempPresets',
          'value': [
            {
              'id': 'c3d4',
              'name': 'PETG',
              'gcode': 'M117 PETG',
              'values': {
                'extruder': {'active': true, 'type': 'heater', 'value': 240},
              },
            },
          ],
        },
      };
      final presets = await client().temperaturePresets();
      expect(requests.first.url.path, '/server/database/item');
      expect(requests.first.url.queryParameters, {
        'namespace': 'mainsail',
        'key': 'presets',
      });
      final [pla, petg] = presets;
      expect(pla.id, 'a1b2');
      expect(pla.name, 'PLA');
      expect(pla.source, MoonrakerPresetSource.mainsail);
      expect(pla.targets, {'extruder': 210, 'heater_bed': 60});
      expect(pla.gcode, isNull);
      expect(petg.id, 'c3d4');
      expect(petg.source, MoonrakerPresetSource.fluidd);
      expect(petg.targets, {'extruder': 240});
      expect(petg.gcode, 'M117 PETG');
    });

    test('are empty without frontend data', () async {
      answer = (_) => #notFound;
      expect(await client().temperaturePresets(), isEmpty);
    });

    test('runs a preset like the frontends', () async {
      await client().runPreset(
        const MoonrakerTemperaturePreset(
          id: 'x',
          name: 'PETG',
          source: MoonrakerPresetSource.fluidd,
          targets: {'extruder': 240, 'heater_bed': 80},
          gcode: 'M117 PETG',
        ),
      );
      expect(scripts(), [
        'SET_HEATER_TEMPERATURE HEATER=extruder TARGET=240.0',
        'SET_HEATER_TEMPERATURE HEATER=heater_bed TARGET=80.0',
        'M117 PETG',
      ]);
    });
  });

  group('Spoolman', () {
    test('reads the status and sets the active spool', () async {
      answer = (r) => switch (r.url.path) {
        '/server/spoolman/status' => {
          'spoolman_connected': true,
          'pending_reports': [
            {'spool_id': 1, 'filament_used': 10},
          ],
          'spool_id': 2,
        },
        _ => {'spool_id': null},
      };
      final moonraker = client();
      final status = await moonraker.spoolmanStatus();
      expect(status.connected, isTrue);
      expect(status.activeSpoolId, 2);
      expect(status.pendingReports, 1);
      expect(await moonraker.setActiveSpool(null), isNull);
      expect(requests.last.url.path, '/server/spoolman/spool_id');
      expect(jsonDecode(requests.last.body), {'spool_id': null});
    });

    test('reads spools through the proxy', () async {
      final spool = {
        'id': 2,
        'filament': {
          'name': 'Reactor Red',
          'vendor': {'id': 2, 'name': 'Fusion'},
          'material': 'PLA',
          'diameter': 1.75,
          'color_hex': 'BD0B0B',
        },
        'remaining_weight': 950,
        'used_weight': 50,
        'remaining_length': 318519.4,
        'archived': false,
      };
      answer = (r) {
        final body = jsonDecode(r.body) as Map<String, dynamic>;
        return {
          'response': body['path'] == '/v1/spool' ? [spool] : spool,
          'error': null,
        };
      };
      final moonraker = client();
      final one = await moonraker.spool(2);
      expect(jsonDecode(requests.last.body), {
        'use_v2_response': true,
        'request_method': 'GET',
        'path': '/v1/spool/2',
      });
      expect(one.filamentName, 'Reactor Red');
      expect(one.vendor, 'Fusion');
      expect(one.material, 'PLA');
      expect(one.colorHex, 'BD0B0B');
      expect(one.remainingWeightG, 950);
      final all = await moonraker.spools();
      expect(all.single.id, 2);
      expect(
        (jsonDecode(requests.last.body) as Map<String, dynamic>)['query'],
        'allow_archived=false',
      );
    });

    test('maps proxy errors', () async {
      answer = (_) => {
        'response': null,
        'error': {'status_code': 404, 'message': 'No spool with ID 9'},
      };
      await expectLater(
        client().spool(9),
        throwsA(
          isA<PrintServerException>()
              .having((e) => e.kind, 'kind', PrintServerErrorKind.notFound)
              .having((e) => e.statusCode, 'statusCode', 404),
        ),
      );
    });
  });

  test('lists and dismisses announcements', () async {
    answer = (r) => switch (r.url.path) {
      '/server/announcements/list' => {
        'entries': [
          {
            'entry_id': 'arksine/moonlight/issue/2',
            'url': 'https://github.com/Arksine/moonlight/issues/2',
            'title': 'Announcement Test Two',
            'description': 'High priority.',
            'priority': 'high',
            'date': 1646855579,
            'dismissed': false,
            'source': 'moonlight',
            'feed': 'moonlight',
          },
        ],
      },
      _ => {'entry_id': 'arksine/moonlight/issue/2'},
    };
    final moonraker = client();
    final [entry] = await moonraker.announcements();
    expect(requests.last.url.queryParameters, {'include_dismissed': 'false'});
    expect(entry.id, 'arksine/moonlight/issue/2');
    expect(entry.highPriority, isTrue);
    expect(
      entry.date,
      DateTime.fromMillisecondsSinceEpoch(1646855579000, isUtc: true),
    );
    await moonraker.dismissAnnouncement(
      entry.id,
      wakeAfter: const Duration(hours: 1),
    );
    expect(requests.last.url.path, '/server/announcements/dismiss');
    expect(jsonDecode(requests.last.body), {
      'entry_id': 'arksine/moonlight/issue/2',
      'wake_time': 3600,
    });
  });

  test('streams spool and announcement changes of a session', () async {
    final moonraker = client();
    final session = moonraker.session(
      reconnect: ReconnectPolicy(baseDelay: Duration.zero, jitter: 0),
    );
    final spools = moonraker.activeSpoolChanges(session).take(2).toList();
    final connections = moonraker.spoolmanConnectionChanges(session).first;
    final news = moonraker.announcementUpdates(session).first;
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
    void notify(String method, Object? param) => socket.push({
      'jsonrpc': '2.0',
      'method': method,
      'params': [param],
    });
    notify('notify_active_spool_set', {'spool_id': 1});
    notify('notify_active_spool_set', {'spool_id': null});
    notify('notify_spoolman_status_changed', {'spoolman_connected': false});
    notify('notify_announcement_update', {
      'entries': [
        {'entry_id': 'arksine/moonraker/issue/349', 'priority': 'normal'},
      ],
    });
    expect(await spools, [1, null]);
    expect(await connections, isFalse);
    expect((await news).single.highPriority, isFalse);
    await session.close();
  });
}
