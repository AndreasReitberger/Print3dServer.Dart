import 'dart:async';

import 'package:ar_rest_api_client/testing.dart';
import 'package:async/async.dart';
import 'package:http/testing.dart';
import 'package:print3d_server_contract/print3d_server_contract.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_moonraker/print3d_server_moonraker.dart';
import 'package:test/test.dart';

void main() {
  final connection = ServerConnection(
    id: 'voron',
    type: PrintServerType.moonraker,
    name: 'Voron 2.4',
    baseUri: Uri.parse('https://printer.local/moonraker/'),
  );
  final noHttp = MockClient(
    (request) async => fail('unexpected request ${request.url}'),
  );

  late FakeWebSocketServer server;

  setUp(() => server = FakeWebSocketServer());

  MoonrakerClient client([
    PrintServerCredentials credentials = PrintServerCredentials.none,
    ServerConnection? on,
  ]) => MoonrakerClient(
    on ?? connection,
    credentials,
    httpClient: noHttp,
    webSocketConnector: server.connect,
  );

  Map<String, Object?> subscribeResult(
    FakeWebSocketConnection socket,
    Map<String, Object?> status,
  ) => {
    'jsonrpc': '2.0',
    'result': {'eventtime': 1.0, 'status': status},
    'id': _lastId(socket, 'printer.objects.subscribe'),
  };

  Map<String, Object?> update(Map<String, Object?> changes) => {
    'jsonrpc': '2.0',
    'method': 'notify_status_update',
    'params': [changes, 2.0],
  };

  test('offers liveStatus', () {
    expect(client().capabilities, contains(PrintServerCapability.liveStatus));
  });

  test('connects lazily and closes the socket on cancel', () async {
    final moonraker = client();
    final stream = moonraker.watch();
    await pumpEventQueue();
    expect(server.connections, isEmpty);

    final statuses = StreamQueue(stream);
    final socket = await _connect(server, statuses);
    expect(socket.uri.toString(), 'wss://printer.local/moonraker/websocket');
    final [identify, list, subscribe] = socket.sentJson;
    expect(identify, containsPair('method', 'server.connection.identify'));
    expect(list, containsPair('method', 'printer.objects.list'));
    expect(subscribe, containsPair('method', 'printer.objects.subscribe'));
    expect(
      ((subscribe! as Map<String, dynamic>)['params']
              as Map<String, dynamic>)['objects']
          as Map<String, dynamic>,
      containsPair('print_stats', null),
    );

    socket.push(
      subscribeResult(socket, {
        'print_stats': {
          'state': 'printing',
          'filename': 'benchy.gcode',
          'print_duration': 600.0,
        },
        'display_status': {'progress': 0.25},
        'extruder': {'temperature': 215.2, 'target': 215.0},
        'heater_bed': {'temperature': 60.1, 'target': 60.0},
      }),
    );
    final first = await statuses.next;
    expect(first.state, PrinterState.printing);
    expect(first.fileName, 'benchy.gcode');
    expect(first.progress, 0.25);
    expect(first.remaining, const Duration(minutes: 30));
    expect(first.temperatures.map((t) => t.sensor), ['extruder', 'heater_bed']);

    socket.push(
      update({
        'display_status': {'progress': 0.5},
        'extruder': {'temperature': 216.0},
      }),
    );
    final second = await statuses.next;
    expect(second.progress, 0.5);
    expect(second.fileName, 'benchy.gcode', reason: 'unchanged fields stay');
    expect(second.temperatures.first.actual, 216.0);
    expect(second.temperatures.first.target, 215.0);

    await statuses.cancel(immediate: true);
    expect(socket.isClosed, isTrue);
    await moonraker.close();
  });

  test('reports offline and resubscribes when Klipper restarts', () async {
    final statuses = StreamQueue(client().watch());
    final socket = await _connect(server, statuses);
    socket.push({
      'jsonrpc': '2.0',
      'error': {'code': 503, 'message': 'Klippy Host not connected'},
      'id': _lastId(socket, 'printer.objects.subscribe'),
    });
    expect((await statuses.next).state, PrinterState.offline);

    socket.push({'jsonrpc': '2.0', 'method': 'notify_klippy_ready'});
    await pumpEventQueue();
    _answerList(socket, ['print_stats', 'extruder', 'heater_generic chamber']);
    await pumpEventQueue();
    final resubscribe = socket.sentJson.last! as Map<String, dynamic>;
    expect(resubscribe['method'], 'printer.objects.subscribe');
    expect(
      (resubscribe['params'] as Map<String, dynamic>)['objects'],
      containsPair('heater_generic chamber', null),
    );
    socket.push(
      subscribeResult(socket, {
        'print_stats': {'state': 'standby'},
      }),
    );
    expect((await statuses.next).state, PrinterState.idle);

    socket.push({'jsonrpc': '2.0', 'method': 'notify_klippy_shutdown'});
    expect((await statuses.next).state, PrinterState.error);
    await pumpEventQueue();
    socket.push({
      'jsonrpc': '2.0',
      'result': {
        'status': {
          'webhooks': {'state': 'shutdown', 'state_message': 'MCU error'},
        },
      },
      'id': _lastId(socket, 'printer.objects.query'),
    });
    final shutdown = await statuses.next;
    expect(shutdown.state, PrinterState.error);
    expect(shutdown.message, 'MCU error');

    socket.push({'jsonrpc': '2.0', 'method': 'notify_klippy_disconnected'});
    expect((await statuses.next).state, PrinterState.offline);
    await statuses.cancel(immediate: true);
  });

  group('watchKlipper', () {
    test('subscribes to toolhead, factors and fans and merges them', () async {
      final statuses = StreamQueue(client().watchKlipper());
      final socket = await _connect(
        server,
        statuses,
        objects: [
          'webhooks',
          'print_stats',
          'toolhead',
          'gcode_move',
          'extruder',
          'heater_bed',
          'fan',
          'fan_generic exhaust',
          'filament_switch_sensor runout',
        ],
      );
      final subscribe = socket.sentJson.last! as Map<String, dynamic>;
      expect(subscribe['method'], 'printer.objects.subscribe');
      expect(
        ((subscribe['params'] as Map<String, dynamic>)['objects']
                as Map<String, dynamic>)
            .keys,
        containsAll([
          'webhooks',
          'toolhead',
          'gcode_move',
          'fan_generic exhaust',
          'filament_switch_sensor runout',
        ]),
      );

      socket.push(
        subscribeResult(socket, {
          'webhooks': {'state': 'ready'},
          'print_stats': {'state': 'standby'},
          'toolhead': {
            'homed_axes': 'xy',
            'position': [10.0, 20.0, 5.0, 0.0],
            'axis_minimum': [0.0, 0.0, -2.0, 0.0],
            'axis_maximum': [250.0, 250.0, 230.0, 0.0],
          },
          'gcode_move': {'speed_factor': 1.0, 'extrude_factor': 0.95},
          'fan_generic exhaust': {'speed': 0.5},
        }),
      );
      final first = await statuses.next;
      expect(first.klippyState, 'ready');
      expect(first.toolhead!.isHomed('xy'), isTrue);
      expect(first.toolhead!.isHomed('xyz'), isFalse);
      expect(first.toolhead!.position, [10.0, 20.0, 5.0, 0.0]);
      expect(first.extrudeFactor, 0.95);
      expect(first.fans.single.object, 'fan_generic exhaust');

      socket.push(
        update({
          'toolhead': {
            'homed_axes': 'xyz',
            'position': [10.0, 20.0, 15.0, 0.0],
          },
        }),
      );
      final second = await statuses.next;
      expect(second.toolhead!.homedAxes, 'xyz');
      expect(second.toolhead!.position![2], 15.0);
      expect(second.toolhead!.axisMaximum, [
        250.0,
        250.0,
        230.0,
        0.0,
      ], reason: 'unchanged fields stay');
      await statuses.cancel(immediate: true);
      expect(socket.isClosed, isTrue);
    });

    test('reports the Klippy state while Klipper is not ready', () async {
      final statuses = StreamQueue(client().watchKlipper());
      final socket = await _connect(server, statuses);
      socket.push(
        subscribeResult(socket, {
          'webhooks': {'state': 'ready'},
        }),
      );
      expect((await statuses.next).klippyState, 'ready');

      socket.push({'jsonrpc': '2.0', 'method': 'notify_klippy_shutdown'});
      final shutdown = await statuses.next;
      expect(shutdown.klippyState, 'shutdown');
      expect(shutdown.toolhead, isNull);
      await statuses.cancel(immediate: true);
    });
  });

  group('a restart of Klipper', () {
    const error = {
      'webhooks': {'state': 'error', 'state_message': 'Unable to open config'},
    };
    const ready = {
      'webhooks': {'state': 'ready', 'state_message': 'Printer is ready'},
      'print_stats': {'state': 'standby'},
      'heater_generic chamber': {'temperature': 30.0},
    };

    MoonrakerClient curious() => MoonrakerClient(
      connection,
      PrintServerCredentials.none,
      httpClient: noHttp,
      webSocketConnector: server.connect,
      klippyCheckInterval: const Duration(milliseconds: 20),
    );

    /// Klipper behind Moonraker: answers every request with [state].
    void Function() answer(
      FakeWebSocketConnection socket,
      String Function() state,
    ) {
      final answered = <Object?>{};
      final timer = Timer.periodic(const Duration(milliseconds: 2), (_) {
        for (final message in [...socket.sentJson]) {
          final {'id': id, 'method': method} = message! as Map<String, dynamic>;
          if (!answered.add(id)) continue;
          final now = state();
          final connected = now != 'disconnected';
          final result = switch (method) {
            'server.info' => {
              'klippy_connected': connected,
              'klippy_state': now,
            },
            'printer.objects.list' when connected => {
              'objects': now == 'ready'
                  ? ['webhooks', 'print_stats', 'heater_generic chamber']
                  : ['webhooks', 'configfile'],
            },
            'printer.objects.subscribe' when connected => {
              'status': switch (now) {
                'ready' => ready,
                'error' => error,
                _ => {
                  'webhooks': {'state': now},
                },
              },
            },
            'server.connection.identify' => {'connection_id': 1},
            _ => null,
          };
          socket.push({
            'jsonrpc': '2.0',
            'id': id,
            if (result != null)
              'result': result
            else
              'error': {'code': 503, 'message': 'Klippy Host not connected'},
          });
        }
      });
      addTearDown(timer.cancel);
      return timer.cancel;
    }

    int asked(FakeWebSocketConnection socket) => socket.sentJson
        .where((m) => (m! as Map)['method'] == 'server.info')
        .length;

    Future<void> restart(
      FakeWebSocketConnection socket,
      void Function(String state) set,
      String end,
    ) async {
      set('disconnected');
      socket.push({'jsonrpc': '2.0', 'method': 'notify_klippy_disconnected'});
      await Future<void>.delayed(const Duration(milliseconds: 50));
      set('startup');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      set(end);
    }

    test('that ends in an error is reported without notification', () async {
      var state = 'ready';
      final connected = server.onConnection.first;
      final statuses = StreamQueue(curious().watch());
      final first = statuses.next;
      final socket = await connected;
      answer(socket, () => state);
      expect((await first).state, PrinterState.idle);

      // The second restart starts in the error of the first one.
      for (var i = 0; i < 2; i++) {
        final offline = statuses.next;
        await restart(socket, (s) => state = s, 'error');
        expect((await offline).state, PrinterState.offline);
        final failed = await statuses.next;
        expect(failed.state, PrinterState.error);
        expect(failed.message, 'Unable to open config');
      }

      // Settled: nothing more to ask.
      final before = asked(socket);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(asked(socket), before);

      final offline = statuses.next;
      await restart(socket, (s) => state = s, 'ready');
      expect((await offline).state, PrinterState.offline);
      final idle = await statuses.next;
      expect(idle.state, PrinterState.idle);
      expect(
        idle.temperatures.map((t) => t.sensor),
        contains('heater_generic chamber'),
        reason: 'the objects are listed again',
      );
      await statuses.cancel(immediate: true);
    });

    test('is noticed when it was not connected at first', () async {
      var state = 'disconnected';
      final connected = server.onConnection.first;
      final statuses = StreamQueue(curious().watchKlipper());
      final first = statuses.next;
      final socket = await connected;
      answer(socket, () => state);
      expect((await first).klippyState, 'disconnected');
      state = 'error';
      final failed = await statuses.next;
      expect(failed.klippyState, 'error');
      expect(failed.klippyMessage, 'Unable to open config');
      await statuses.cancel(immediate: true);
    });

    test('is not waited for after the stream is cancelled', () async {
      final connected = server.onConnection.first;
      final statuses = StreamQueue(curious().watch());
      final first = statuses.next;
      final socket = await connected;
      answer(socket, () => 'disconnected');
      expect((await first).state, PrinterState.offline);
      await statuses.cancel(immediate: true);
      final before = asked(socket);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(asked(socket), before);
    });

    test('keeps the newest objects when lists overlap', () async {
      final statuses = StreamQueue(curious().watch());
      final socket = await _connect(server, statuses);
      socket.push({
        'jsonrpc': '2.0',
        'error': {'code': 503, 'message': 'Klippy Host not connected'},
        'id': _lastId(socket, 'printer.objects.subscribe'),
      });
      expect((await statuses.next).state, PrinterState.offline);
      while (asked(socket) == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      socket.push({
        'jsonrpc': '2.0',
        'id': _lastId(socket, 'server.info'),
        'result': {'klippy_connected': true, 'klippy_state': 'error'},
      });
      await pumpEventQueue();
      final old = _lastId(socket, 'printer.objects.list');
      socket.push({'jsonrpc': '2.0', 'method': 'notify_klippy_ready'});
      await pumpEventQueue();
      _answerList(socket, ['webhooks', 'heater_generic chamber']);
      await pumpEventQueue();
      final subscribed = _lastId(socket, 'printer.objects.subscribe');
      socket.push({
        'jsonrpc': '2.0',
        'id': old,
        'result': {
          'objects': ['webhooks'],
        },
      });
      await pumpEventQueue();
      expect(_lastId(socket, 'printer.objects.subscribe'), subscribed);
      await statuses.cancel(immediate: true);
    });
  });

  group('lost connection', () {
    test('is reported, then the status is read again', () async {
      final statuses = StreamQueue(client().watch());
      final socket = await _connect(server, statuses);
      socket.push(
        subscribeResult(socket, {
          'print_stats': {'state': 'printing'},
        }),
      );
      expect((await statuses.next).state, PrinterState.printing);

      final reconnected = server.onConnection.first;
      await socket.drop();
      await expectLater(
        statuses.next,
        throwsA(isPrintServerException(PrintServerErrorKind.unreachable)),
      );

      final second = await reconnected;
      await pumpEventQueue();
      second.push({
        'jsonrpc': '2.0',
        'result': {'connection_id': 2},
        'id': _lastId(second, 'server.connection.identify'),
      });
      await pumpEventQueue();
      second.push(
        subscribeResult(second, {
          'print_stats': {'state': 'standby'},
        }),
      );
      expect((await statuses.next).state, PrinterState.idle);
      await statuses.cancel(immediate: true);
    });

    MoonrakerClient impatient() => MoonrakerClient(
      connection,
      PrintServerCredentials.none,
      httpClient: noHttp,
      webSocketConnector: server.connect,
      liveCheckInterval: const Duration(milliseconds: 40),
    );

    test('is noticed when the server just stops answering', () async {
      final statuses = StreamQueue(impatient().watchKlipper());
      final socket = await _connect(server, statuses);
      socket.push(
        subscribeResult(socket, {
          'webhooks': {'state': 'ready'},
        }),
      );
      expect((await statuses.next).klippyState, 'ready');

      await expectLater(
        statuses.next,
        throwsA(isPrintServerException(PrintServerErrorKind.unreachable)),
      );
      expect(await statuses.hasNext, isFalse);
      expect(socket.isClosed, isTrue);
    });

    test('is not reported while a quiet server answers', () async {
      final events = <Object?>[];
      final connected = server.onConnection.first;
      final subscription = impatient().watch().listen(
        events.add,
        onError: events.add,
      );
      final socket = await connected;
      final answered = <Object?>{};
      final answers = Timer.periodic(const Duration(milliseconds: 5), (_) {
        for (final message in socket.sentJson) {
          final {'id': id, 'method': method} = message! as Map<String, dynamic>;
          if (!answered.add(id)) continue;
          socket.push({
            'jsonrpc': '2.0',
            'id': id,
            'result': switch (method) {
              'printer.objects.list' => {
                'objects': ['print_stats'],
              },
              'printer.objects.subscribe' => {
                'status': {
                  'print_stats': {'state': 'standby'},
                },
              },
              _ => <String, Object?>{},
            },
          });
        }
      });
      await Future<void>.delayed(const Duration(milliseconds: 500));
      answers.cancel();
      expect(
        socket.sentJson.where((m) => (m! as Map)['method'] == 'server.info'),
        isNotEmpty,
      );
      expect(events, [isA<PrinterStatus>()]);
      await subscription.cancel();
    });
  });

  test('identifies with the API key', () async {
    final moonraker = client(
      const PrintServerCredentials(apiKey: 'fake-api-key'),
      ServerConnection(
        id: 'voron',
        type: PrintServerType.moonraker,
        name: 'Voron 2.4',
        baseUri: Uri.parse('http://printer.local'),
        authKind: PrintServerAuthKind.apiKey,
      ),
    );
    final statuses = StreamQueue(moonraker.watch());
    final socket = await _connect(server, statuses);
    expect(socket.uri.scheme, 'ws');
    expect(socket.headers['x-api-key'], 'fake-api-key');
    final identify = socket.sentJson.first! as Map<String, dynamic>;
    expect(
      (identify['params'] as Map<String, dynamic>)['api_key'],
      'fake-api-key',
    );
    await statuses.cancel(immediate: true);
  });

  test('reports an unreachable server as PrintServerException', () async {
    server.refuseNext = 1;
    await expectLater(
      client().watch(),
      emitsInOrder([
        emitsError(isPrintServerException(PrintServerErrorKind.unreachable)),
        emitsDone,
      ]),
    );
  });

  test('reports invalid JSON as badResponse and keeps listening', () async {
    final statuses = StreamQueue(client().watch());
    final socket = await _connect(server, statuses);
    socket.push('not json');
    await expectLater(statuses.next, throwsA(isA<PrintServerException>()));
    socket.push(
      subscribeResult(socket, {
        'print_stats': {'state': 'standby'},
      }),
    );
    expect((await statuses.next).state, PrinterState.idle);
    await statuses.cancel(immediate: true);
  });
}

/// Starts listening to [statuses], waits for the socket and answers the
/// identification.
Future<FakeWebSocketConnection> _connect(
  FakeWebSocketServer server,
  StreamQueue<Object?> statuses, {
  List<String> objects = const [
    'webhooks',
    'print_stats',
    'display_status',
    'extruder',
    'heater_bed',
    'fan',
  ],
}) async {
  final connected = server.onConnection.first;
  unawaited(statuses.peek.then((_) {}, onError: (_) {}));
  final socket = await connected;
  await pumpEventQueue();
  socket.push({
    'jsonrpc': '2.0',
    'result': {'connection_id': 1},
    'id': _lastId(socket, 'server.connection.identify'),
  });
  await pumpEventQueue();
  _answerList(socket, objects);
  await pumpEventQueue();
  return socket;
}

/// Answers the last `printer.objects.list` request with [objects].
void _answerList(FakeWebSocketConnection socket, List<String> objects) =>
    socket.push({
      'jsonrpc': '2.0',
      'result': {'objects': objects},
      'id': _lastId(socket, 'printer.objects.list'),
    });

/// Id of the last request for [method] that the client sent.
int _lastId(FakeWebSocketConnection socket, String method) =>
    (socket.sentJson.lastWhere(
              (m) => (m! as Map<String, dynamic>)['method'] == method,
            )!
            as Map<String, dynamic>)['id']
        as int;
