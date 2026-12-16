import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    show ReconnectPolicy;
import 'package:ar_rest_api_client/testing.dart';
import 'package:async/async.dart';
import 'package:http/testing.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_moonraker/print3d_server_moonraker.dart';
import 'package:test/test.dart';

/// Replays a WebSocket transcript (`test/fixtures/moonraker_websocket/`)
/// against a [FakeWebSocketServer]. Steps:
///
/// - `expect`: waits for the next request of that method from the client
///   and answers it with `result` (or `error`);
/// - `push`: sends a server message, for example a notification;
/// - `drop`: closes the connection and waits for the client to reconnect.
final class _Transcript {
  new(this.server, String path)
    : _steps = Queue.of(
        ((jsonDecode(File(path).readAsStringSync())
                    as Map<String, dynamic>)['steps']
                as List<dynamic>)
            .cast<Map<String, dynamic>>(),
      );

  final FakeWebSocketServer server;
  final Queue<Map<String, dynamic>> _steps;
  final _answered = <Object?>{};
  FakeWebSocketConnection? _socket;

  bool get isDone => _steps.isEmpty;

  /// Runs steps until [until] holds for the next step (or all are done).
  Future<void> run({bool Function(Map<String, dynamic> step)? until}) async {
    while (_steps.isNotEmpty && !(until?.call(_steps.first) ?? false)) {
      final step = _steps.removeFirst();
      if (step['expect'] case final String method) {
        final request = await _next(method);
        _socket!.push({
          'jsonrpc': '2.0',
          if (step.containsKey('error'))
            'error': step['error']
          else
            'result': step['result'],
          'id': request['id'],
        });
        await pumpEventQueue();
      } else if (step['push'] case final Object message) {
        _socket!.push(message);
        await pumpEventQueue();
      } else if (step['drop'] == true) {
        final reconnected = server.onConnection.first;
        await _socket!.drop();
        _socket = await reconnected;
        _answered.clear();
        await pumpEventQueue();
      } else {
        fail('Unknown transcript step $step');
      }
    }
  }

  /// Connects [session] through the first `expect` step.
  Future<void> connect(MoonrakerSession session) async {
    final connected = server.onConnection.first;
    final connecting = session.connect();
    _socket = await connected;
    await pumpEventQueue();
    await run(until: (s) => s['expect'] != 'server.connection.identify');
    await connecting;
  }

  Future<Map<String, dynamic>> _next(String method) async {
    for (var i = 0; i < 100; i++) {
      for (final message in _socket!.sentJson.cast<Map<String, dynamic>>()) {
        if (message['method'] == method && _answered.add(message['id'])) {
          return message;
        }
      }
      await pumpEventQueue();
    }
    fail('The client did not send $method');
  }
}

void main() {
  final connection = ServerConnection(
    id: 'trident',
    type: PrintServerType.moonraker,
    name: 'Trident',
    baseUri: Uri.parse('http://printer.local:7125'),
  );

  test('v0.11 session: subscribe, deltas, shutdown, reconnect', () async {
    final server = FakeWebSocketServer();
    final transcript = _Transcript(
      server,
      'test/fixtures/moonraker_websocket/v0.11/session_lifecycle.json',
    );
    final session = MoonrakerClient(
      connection,
      PrintServerCredentials.none,
      httpClient: MockClient((r) async => fail('unexpected ${r.url}')),
      webSocketConnector: server.connect,
    ).session(reconnect: ReconnectPolicy(baseDelay: Duration.zero, jitter: 0));
    final statuses = StreamQueue(session.status);
    unawaited(statuses.hasNext);

    await transcript.connect(session);
    expect(session.connectionId, 1730000001);

    final subscribed = session.subscribe({
      'webhooks': null,
      'print_stats': null,
      'display_status': null,
      'extruder': null,
      'heater_bed': null,
    });
    await transcript.run(until: (s) => s.containsKey('push'));
    final snapshot = await subscribed;
    expect(snapshot.klippyState, KlippyState.ready);
    expect(snapshot.objects['display_status']!['progress'], 0.38);
    expect((await statuses.next).snapshot, isTrue);

    await transcript.run(
      until: (s) => switch (s['push']) {
        {'method': 'notify_klippy_shutdown'} => true,
        _ => false,
      },
    );
    final delta = await statuses.next;
    expect(delta.snapshot, isFalse);
    expect(delta.objects['display_status']!['progress'], 0.39);
    expect(delta.objects['extruder'], {
      'temperature': 250.1,
      'target': 250.0,
      'power': 0.61,
    });

    await transcript.run(until: (s) => s['drop'] == true);
    final shutdown = await statuses.next;
    expect(shutdown.klippyState, KlippyState.shutdown);
    final withMessage = await statuses.next;
    expect(withMessage.klippyMessage, "MCU 'mcu' shutdown: Timer too close");

    await transcript.run();
    expect(transcript.isDone, isTrue);
    expect(session.connectionId, 1730000002);
    var fresh = await statuses.next;
    while (!fresh.snapshot) {
      fresh = await statuses.next;
    }
    expect(fresh.klippyState, KlippyState.shutdown);
    expect(fresh.objects['print_stats']!['state'], 'error');
    await session.close();
  });
}
