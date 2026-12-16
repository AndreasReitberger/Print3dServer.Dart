import 'dart:convert';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    show ReconnectPolicy;
import 'package:ar_rest_api_client/testing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_moonraker/print3d_server_moonraker.dart';
import 'package:test/test.dart';

/// Answers are shaped after the Moonraker documentation (machine.md,
/// update_manager.md, devices.md, server.md, jsonrpc_notifications.md),
/// not recorded from a device. Host names and addresses are made up.
Map<String, dynamic> _updateStatus() => {
  'busy': false,
  'github_rate_limit': 60,
  'github_requests_remaining': 57,
  'github_limit_reset_time': 1615836932,
  'version_info': {
    'system': {
      'name': 'system',
      'configured_type': 'system',
      'package_count': 2,
      'package_list': ['libtiff5', 'rpi-eeprom'],
    },
    'klipper': {
      'name': 'klipper',
      'configured_type': 'git_repo',
      'channel': 'dev',
      'is_valid': true,
      'is_dirty': false,
      'corrupt': false,
      'version': 'v0.12.0-1',
      'remote_version': 'v0.12.0-41',
      'rollback_version': 'v0.11.0-340',
      'commits_behind': [
        {'sha': 'abc', 'subject': 'one'},
        {'sha': 'def', 'subject': 'two'},
      ],
      'warnings': <String>[],
      'anomalies': ['Detached HEAD detected'],
    },
    'mainsail': {
      'name': 'mainsail',
      'configured_type': 'web',
      'channel': 'stable',
      'version': 'v2.13.0',
      'remote_version': 'v2.13.0',
      'is_valid': true,
      'warnings': <String>[],
      'anomalies': <String>[],
    },
  },
};

Map<String, dynamic> _procStats() => {
  'moonraker_stats': [
    {'time': 1626612666.8, 'cpu_usage': 2.66, 'memory': 24732},
    {'time': 1626612667.8, 'cpu_usage': 2.62, 'memory': 24800},
  ],
  'throttled_state': {
    'bits': 1,
    'flags': ['Under-Voltage Detected'],
  },
  'cpu_temp': 45.6,
  'network': {
    'wlan0': {'rx_bytes': 48471767, 'tx_bytes': 113430843, 'bandwidth': 4455.9},
  },
  'system_cpu_usage': {'cpu': 2.53, 'cpu0': 3.03},
  'system_memory': {'total': 945364, 'available': 500000, 'used': 445364},
  'system_uptime': 2876970.5,
  'websocket_connections': 4,
};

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

  String sent(http.Request r) => '${r.method} ${r.url.path}';

  test('reads the system info', () async {
    answers['/machine/system_info'] = {
      'system_info': {
        'provider': 'systemd_dbus',
        'cpu_info': {
          'cpu_count': 4,
          'cpu_desc': 'ARMv7 Processor rev 4 (v7l)',
          'model': 'Raspberry Pi 3 Model B Rev 1.2',
          'total_memory': 945364,
          'memory_units': 'kB',
        },
        'distribution': {'name': 'Raspbian GNU/Linux 10 (buster)'},
        'available_services': ['klipper', 'moonraker', 'crowsnest'],
        'service_state': {
          'klipper': {'active_state': 'active', 'sub_state': 'running'},
          'crowsnest': {'active_state': 'failed', 'sub_state': 'failed'},
        },
        'virtualization': {'virt_type': 'none', 'virt_identifier': 'none'},
      },
    };
    final info = await client().systemInfo();
    expect(info.model, 'Raspberry Pi 3 Model B Rev 1.2');
    expect(info.cpuCount, 4);
    expect(info.totalMemoryKb, 945364);
    expect(info.distribution, 'Raspbian GNU/Linux 10 (buster)');
    expect(info.services, ['klipper', 'moonraker', 'crowsnest']);
    expect(info.serviceStates['klipper']!.isActive, isTrue);
    expect(info.serviceStates['crowsnest']!.isActive, isFalse);
    expect(info.virtualization, isNull);
  });

  test('reads process statistics', () async {
    answers['/machine/proc_stats'] = _procStats();
    final stats = await client().procStats();
    expect(stats.cpuTemperature, 45.6);
    expect(stats.cpuUsage, 2.53);
    expect(stats.moonrakerCpuUsage, 2.62);
    expect(stats.moonrakerMemoryKb, 24800);
    expect(stats.memoryUsedKb, 445364);
    expect(stats.uptime, const Duration(milliseconds: 2876970500));
    expect(stats.websocketConnections, 4);
    expect(stats.throttledFlags, ['Under-Voltage Detected']);
    expect(stats.network['wlan0']!.bandwidth, 4455.9);
  });

  test('restarts a service', () async {
    final moonraker = client();
    await moonraker.restartService('klipper');
    expect(sent(requests.single), 'POST /machine/services/restart');
    expect(jsonDecode(requests.single.body), {'service': 'klipper'});
    expect(() => moonraker.restartService(' '), throwsArgumentError);
  });

  test('reads the temperature store', () async {
    answers['/server/temperature_store'] = {
      'extruder': {
        'temperatures': [21.05, 21.1],
        'targets': [0, 200],
        'powers': [0, 0.5],
      },
      'temperature_sensor chamber': {
        'temperatures': [null, 30.5],
      },
    };
    final store = await client().temperatureStore(includeMonitors: true);
    expect(requests.single.url.queryParameters, {'include_monitors': 'true'});
    expect(store['extruder']!.targets, [0, 200]);
    expect(store['extruder']!.powers, [0, 0.5]);
    expect(store['extruder']!.speeds, isNull);
    expect(store['temperature_sensor chamber']!.temperatures, [null, 30.5]);
  });

  test('reads and refreshes the update status', () async {
    answers['/machine/update/status'] = _updateStatus();
    answers['/machine/update/refresh'] = _updateStatus();
    final moonraker = client();
    final status = await moonraker.updateStatus();
    expect(status.busy, isFalse);
    expect(status.githubRequestsRemaining, 57);
    final byName = {for (final s in status.software) s.name: s};
    expect(byName['system']!.hasUpdate, isTrue);
    expect(byName['system']!.packageCount, 2);
    final klipper = byName['klipper']!;
    expect(klipper.hasUpdate, isTrue);
    expect(klipper.commitsBehind, 2);
    expect(klipper.remoteVersion, 'v0.12.0-41');
    expect(klipper.anomalies, ['Detached HEAD detected']);
    expect(byName['mainsail']!.hasUpdate, isFalse);
    expect(status.updatable.map((s) => s.name), ['system', 'klipper']);

    await moonraker.refreshUpdates();
    await moonraker.refreshUpdates(name: 'klipper');
    expect(sent(requests[1]), 'POST /machine/update/refresh');
    expect(requests[1].body, isEmpty);
    expect(jsonDecode(requests[2].body), {'name': 'klipper'});
  });

  test('lists and switches power devices', () async {
    answers['/machine/device_power/devices'] = {
      'devices': [
        {
          'device': 'printer',
          'status': 'off',
          'locked_while_printing': true,
          'type': 'tasmota',
        },
        {'device': 'light', 'status': 'init', 'type': 'gpio'},
      ],
    };
    answers['/machine/device_power/device'] = {'printer': 'on'};
    final moonraker = client();
    final devices = await moonraker.powerDevices();
    expect(devices.first.name, 'printer');
    expect(devices.first.state, MoonrakerPowerState.off);
    expect(devices.first.lockedWhilePrinting, isTrue);
    expect(devices.first.type, 'tasmota');
    expect(devices.last.state, MoonrakerPowerState.init);

    expect(
      await moonraker.setPower('printer', MoonrakerPowerAction.on),
      MoonrakerPowerState.on,
    );
    expect(sent(requests.last), 'POST /machine/device_power/device');
    expect(jsonDecode(requests.last.body), {
      'device': 'printer',
      'action': 'on',
    });
  });

  test('streams machine notifications of a session', () async {
    final moonraker = client();
    final session = moonraker.session(
      reconnect: ReconnectPolicy(baseDelay: Duration.zero, jitter: 0),
    );
    final stats = moonraker.procStatChanges(session).first;
    final services = moonraker.serviceStateChanges(session).first;
    final updates = moonraker.updateRefreshes(session).first;
    final power = moonraker.powerChanges(session).first;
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
    notify('notify_proc_stat_update', {
      ..._procStats(),
      'moonraker_stats': {'time': 1.0, 'cpu_usage': 1.99, 'memory': 23636},
    });
    notify('notify_service_state_changed', {
      'klipper': {'active_state': 'inactive', 'sub_state': 'dead'},
    });
    notify('notify_update_refreshed', _updateStatus());
    notify('notify_power_changed', {
      'device': 'printer',
      'status': 'on',
      'locked_while_printing': false,
      'type': 'shelly',
    });
    expect((await stats).moonrakerCpuUsage, 1.99);
    expect((await services)['klipper']!.isActive, isFalse);
    expect((await updates).software, hasLength(3));
    expect((await power).state, MoonrakerPowerState.on);
    await session.close();
  });
}
