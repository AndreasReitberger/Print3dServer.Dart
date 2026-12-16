import 'dart:async';
import 'dart:convert';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    show ReconnectPolicy;
import 'package:ar_rest_api_client/testing.dart';
import 'package:async/async.dart';
import 'package:http/http.dart' as http;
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
    baseUri: Uri.parse('http://printer.local:7125'),
  );
  final noHttp = MockClient(
    (request) async => fail('unexpected request ${request.url}'),
  );

  late FakeWebSocketServer server;

  setUp(() => server = FakeWebSocketServer());

  MoonrakerSession session({
    ServerConnection? on,
    PrintServerCredentials credentials = PrintServerCredentials.none,
    http.Client? httpClient,
    Duration callTimeout = const Duration(seconds: 30),
  }) =>
      MoonrakerClient(
        on ?? connection,
        credentials,
        httpClient: httpClient ?? noHttp,
        webSocketConnector: server.connect,
      ).session(
        reconnect: ReconnectPolicy(baseDelay: Duration.zero, jitter: 0),
        callTimeout: callTimeout,
      );

  /// Connects [session] and answers the identification.
  Future<FakeWebSocketConnection> open(MoonrakerSession session) async {
    final connected = server.onConnection.first;
    final connecting = session.connect();
    final socket = await connected;
    await pumpEventQueue();
    _answer(socket, 'server.connection.identify', {'connection_id': 42});
    await connecting;
    return socket;
  }

  test('identifies and becomes ready', () async {
    final moonraker = session();
    expect(moonraker.state, MoonrakerSessionState.idle);
    final states = <MoonrakerSessionState>[];
    moonraker.states.listen(states.add);
    final socket = await open(moonraker);

    expect(socket.uri.toString(), 'ws://printer.local:7125/websocket');
    final identify = socket.sentJson.single! as Map<String, dynamic>;
    expect(identify['method'], 'server.connection.identify');
    expect(
      identify['params'],
      allOf(
        containsPair('client_name', 'print3d_server_moonraker'),
        isNot(contains('api_key')),
        isNot(contains('access_token')),
      ),
    );
    expect(moonraker.isReady, isTrue);
    expect(moonraker.connectionId, 42);
    await moonraker.close();
    expect(states, [
      MoonrakerSessionState.connecting,
      MoonrakerSessionState.ready,
      MoonrakerSessionState.closed,
    ]);
    expect(socket.isClosed, isTrue);
  });

  test('matches answers to calls by id', () async {
    final moonraker = session();
    final socket = await open(moonraker);

    final info = moonraker.call('server.info');
    final query = moonraker.call('printer.objects.query', {
      'objects': {'toolhead': null},
    });
    await pumpEventQueue();
    final [_, infoRequest, queryRequest] = socket.sentJson
        .cast<Map<String, dynamic>>();
    expect(queryRequest['params'], {
      'objects': {'toolhead': null},
    });
    expect(infoRequest, isNot(contains('params')));

    socket
      ..push({
        'jsonrpc': '2.0',
        'result': {'status': 'query'},
        'id': queryRequest['id'],
      })
      ..push({
        'jsonrpc': '2.0',
        'result': {'klippy_state': 'ready'},
        'id': infoRequest['id'],
      });
    expect(await info, {'klippy_state': 'ready'});
    expect(await query, {'status': 'query'});
    await moonraker.close();
  });

  test('maps JSON-RPC errors to PrintServerExceptions', () async {
    final moonraker = session();
    final socket = await open(moonraker);

    Future<void> expectError(int code, PrintServerErrorKind kind) async {
      final call = moonraker.call('printer.print.start', {'filename': 'x'});
      await pumpEventQueue();
      socket.push({
        'jsonrpc': '2.0',
        'error': {'code': code, 'message': 'failed'},
        'id': _lastId(socket, 'printer.print.start'),
      });
      await expectLater(
        call,
        throwsA(
          isA<PrintServerException>()
              .having((e) => e.kind, 'kind', kind)
              .having((e) => e.statusCode, 'statusCode', code),
        ),
      );
    }

    await expectError(401, PrintServerErrorKind.unauthorized);
    await expectError(403, PrintServerErrorKind.forbidden);
    await expectError(404, PrintServerErrorKind.notFound);
    await expectError(-32601, PrintServerErrorKind.notFound);
    await expectError(400, PrintServerErrorKind.server);
    await expectError(503, PrintServerErrorKind.server);
    await moonraker.close();
  });

  test('times out calls without an answer', () async {
    final moonraker = session(callTimeout: const Duration(milliseconds: 50));
    await open(moonraker);
    await expectLater(
      moonraker.call('server.info'),
      throwsA(isPrintServerException(PrintServerErrorKind.timeout)),
    );
    await moonraker.close();
  });

  test('forwards notifications', () async {
    final moonraker = session();
    final notifications = _listen(moonraker.notifications);
    final socket = await open(moonraker);

    socket.push({
      'jsonrpc': '2.0',
      'method': 'notify_gcode_response',
      'params': ['// echo: ok'],
    });
    final response = await notifications.next;
    expect(response.method, 'notify_gcode_response');
    expect(response.params, ['// echo: ok']);

    socket.push({'jsonrpc': '2.0', 'method': 'notify_filelist_changed'});
    expect((await notifications.next).params, isEmpty);
    await moonraker.close();
    expect(await notifications.hasNext, isFalse);
  });

  test('subscribes, merges updates and tracks Klipper', () async {
    final moonraker = session();
    final statuses = _listen(moonraker.status);
    final socket = await open(moonraker);

    final first = moonraker.subscribe({
      'extruder': null,
      'toolhead': ['position'],
    });
    await pumpEventQueue();
    final request = socket.sentJson.last! as Map<String, dynamic>;
    expect(request['params'], {
      'objects': {
        'extruder': null,
        'toolhead': ['position'],
      },
    });
    _answer(socket, 'printer.objects.subscribe', {
      'eventtime': 1.0,
      'status': {
        'extruder': {'temperature': 20.5, 'target': 0.0},
        'toolhead': {
          'position': [0, 0, 0, 0],
        },
      },
    });
    final snapshot = await first;
    expect(snapshot.klippyReady, isTrue);
    expect(snapshot.snapshot, isTrue);
    expect(snapshot.objects['extruder'], {'temperature': 20.5, 'target': 0.0});
    expect((await statuses.next).snapshot, isTrue);

    socket.push({
      'jsonrpc': '2.0',
      'method': 'notify_status_update',
      'params': [
        {
          'extruder': {'target': 210.0},
        },
        2.0,
      ],
    });
    final update = await statuses.next;
    expect(update.snapshot, isFalse);
    expect(update.objects['extruder'], {'temperature': 20.5, 'target': 210.0});
    expect(() => update.objects['extruder']!['x'] = 1, throwsUnsupportedError);

    socket.push({'jsonrpc': '2.0', 'method': 'notify_klippy_shutdown'});
    final shutdown = await statuses.next;
    expect(shutdown.klippyReady, isFalse);
    expect(shutdown.objects, isEmpty);

    socket.push({'jsonrpc': '2.0', 'method': 'notify_klippy_ready'});
    await pumpEventQueue();
    expect(
      socket.sentJson.last,
      containsPair('method', 'printer.objects.subscribe'),
    );
    _answer(socket, 'printer.objects.subscribe', {
      'status': {
        'extruder': {'temperature': 21.0, 'target': 0.0},
      },
    });
    expect((await statuses.next).klippyReady, isTrue);
    await moonraker.close();
  });

  test('tracks the Klippy state and reads the shutdown message', () async {
    final moonraker = session();
    final statuses = _listen(moonraker.status);
    final socket = await open(moonraker);
    final subscribed = moonraker.subscribe({'webhooks': null});
    await pumpEventQueue();
    _answer(socket, 'printer.objects.subscribe', {
      'status': {
        'webhooks': {'state': 'startup', 'state_message': 'Starting'},
      },
    });
    final startup = await subscribed;
    expect(startup.klippyState, KlippyState.startup);
    expect(startup.klippyMessage, 'Starting');
    await statuses.next;

    socket.push({
      'jsonrpc': '2.0',
      'method': 'notify_status_update',
      'params': [
        {
          'webhooks': {'state': 'ready', 'state_message': 'Printer is ready'},
        },
        2.0,
      ],
    });
    final ready = await statuses.next;
    expect(ready.klippyState, KlippyState.ready);
    expect(ready.klippyMessage, 'Printer is ready');

    socket.push({'jsonrpc': '2.0', 'method': 'notify_klippy_shutdown'});
    final shutdown = await statuses.next;
    expect(shutdown.klippyState, KlippyState.shutdown);
    expect(shutdown.klippyMessage, isNull);
    await pumpEventQueue();
    _answer(socket, 'printer.objects.query', {
      'status': {
        'webhooks': {
          'state': 'shutdown',
          'state_message': 'MCU shutdown: Timer too close',
        },
      },
    });
    final withMessage = await statuses.next;
    expect(withMessage.klippyState, KlippyState.shutdown);
    expect(withMessage.klippyMessage, 'MCU shutdown: Timer too close');

    socket.push({'jsonrpc': '2.0', 'method': 'notify_klippy_disconnected'});
    expect((await statuses.next).klippyState, KlippyState.disconnected);
    await moonraker.close();
  });

  test('reports Klipper not ready when subscribing fails with 503', () async {
    final moonraker = session();
    final socket = await open(moonraker);
    final subscribed = moonraker.subscribe({'print_stats': null});
    await pumpEventQueue();
    socket.push({
      'jsonrpc': '2.0',
      'error': {'code': 503, 'message': 'Klippy Host not connected'},
      'id': _lastId(socket, 'printer.objects.subscribe'),
    });
    final status = await subscribed;
    expect(status.klippyReady, isFalse);
    expect(status.objects, isEmpty);
    expect(status.klippyState, KlippyState.disconnected);
    expect(status.klippyMessage, 'Klippy Host not connected');
    await moonraker.close();
  });

  test('fails pending calls on connection loss, then identifies and '
      'subscribes again', () async {
    final moonraker = session();
    final statuses = _listen(moonraker.status);
    final first = await open(moonraker);
    final subscribed = moonraker.subscribe({'print_stats': null});
    await pumpEventQueue();
    _answer(first, 'printer.objects.subscribe', {
      'status': {
        'print_stats': {'state': 'printing'},
      },
    });
    await subscribed;
    await statuses.next;

    final pending = moonraker.call('printer.print.pause');
    await pumpEventQueue();
    final reconnected = server.onConnection.first;
    await first.drop();
    await expectLater(
      pending,
      throwsA(isPrintServerException(PrintServerErrorKind.unreachable)),
    );
    expect(moonraker.isReady, isFalse);

    final second = await reconnected;
    await pumpEventQueue();
    expect(
      second.sentJson.single,
      containsPair('method', 'server.connection.identify'),
    );
    _answer(second, 'server.connection.identify', {'connection_id': 43});
    await pumpEventQueue();
    expect(moonraker.connectionId, 43);
    expect(
      second.sentJson.last,
      containsPair('method', 'printer.objects.subscribe'),
    );
    _answer(second, 'printer.objects.subscribe', {
      'status': {
        'print_stats': {'state': 'paused'},
      },
    });
    final fresh = await statuses.next;
    expect(fresh.snapshot, isTrue);
    expect(fresh.objects['print_stats'], {'state': 'paused'});
    await moonraker.close();
  });

  test('identifies with the API key', () async {
    final moonraker = session(
      on: connection.copyWith(authKind: PrintServerAuthKind.apiKey),
      credentials: const PrintServerCredentials(apiKey: 'fake-api-key'),
    );
    final socket = await open(moonraker);
    expect(socket.headers['x-api-key'], 'fake-api-key');
    expect(
      (socket.sentJson.first! as Map<String, dynamic>)['params'],
      containsPair('api_key', 'fake-api-key'),
    );
    await moonraker.close();
  });

  test('refreshes a rejected access token once', () async {
    var logins = 0;
    final httpClient = MockClient((request) async {
      expect(request.url.path, '/access/login');
      logins++;
      return http.Response(
        jsonEncode({
          'result': {'token': 'fake-token-$logins'},
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    final moonraker = session(
      on: connection.copyWith(
        authKind: PrintServerAuthKind.login,
        username: 'fake-user',
      ),
      credentials: const PrintServerCredentials(
        password: 'fake-password',
        token: 'fake-expired-token',
      ),
      httpClient: httpClient,
    );
    final connected = server.onConnection.first;
    final connecting = moonraker.connect();
    final socket = await connected;
    await pumpEventQueue();
    final identify = socket.sentJson.single! as Map<String, dynamic>;
    expect(
      identify['params'],
      containsPair('access_token', 'fake-expired-token'),
    );
    expect(logins, 0);

    socket.push({
      'jsonrpc': '2.0',
      'error': {'code': 401, 'message': 'Unauthorized'},
      'id': identify['id'],
    });
    await pumpEventQueue();
    expect(logins, 1);
    expect(
      (socket.sentJson.last! as Map<String, dynamic>)['params'],
      containsPair('access_token', 'fake-token-1'),
    );
    _answer(socket, 'server.connection.identify', {'connection_id': 1});
    await connecting;
    expect(moonraker.isReady, isTrue);
    await moonraker.close();
  });

  test('logs in before the first identification', () async {
    final httpClient = MockClient(
      (request) async => http.Response(
        jsonEncode({
          'result': {'token': 'fake-token', 'refresh_token': 'fake-refresh'},
        }),
        200,
        headers: {'content-type': 'application/json'},
      ),
    );
    final moonraker = session(
      on: connection.copyWith(
        authKind: PrintServerAuthKind.login,
        username: 'fake-user',
      ),
      credentials: const PrintServerCredentials(password: 'fake-password'),
      httpClient: httpClient,
    );
    final socket = await open(moonraker);
    expect(
      (socket.sentJson.first! as Map<String, dynamic>)['params'],
      containsPair('access_token', 'fake-token'),
    );
    await moonraker.close();
  });

  test('closes when the identification is rejected', () async {
    final moonraker = session();
    final connected = server.onConnection.first;
    final connecting = moonraker.connect();
    final socket = await connected;
    await pumpEventQueue();
    socket.push({
      'jsonrpc': '2.0',
      'error': {'code': 401, 'message': 'Unauthorized'},
      'id': _lastId(socket, 'server.connection.identify'),
    });
    await expectLater(
      connecting,
      throwsA(isPrintServerException(PrintServerErrorKind.unauthorized)),
    );
    expect(moonraker.state, MoonrakerSessionState.closed);
    await expectLater(
      moonraker.call('server.info'),
      throwsA(isPrintServerException(PrintServerErrorKind.unreachable)),
    );
  });

  test('reports an unreachable server', () async {
    server.refuseNext = 1;
    final moonraker = session();
    await expectLater(
      moonraker.connect(),
      throwsA(isPrintServerException(PrintServerErrorKind.unreachable)),
    );
    expect(moonraker.state, MoonrakerSessionState.closed);
  });
}

/// A queue that listens to [stream] right away, so broadcast events are
/// not lost before the first `next`.
StreamQueue<T> _listen<T>(Stream<T> stream) {
  final queue = StreamQueue(stream);
  unawaited(queue.hasNext);
  return queue;
}

/// Answers the last request for [method] with [result].
void _answer(FakeWebSocketConnection socket, String method, Object? result) =>
    socket.push({
      'jsonrpc': '2.0',
      'result': result,
      'id': _lastId(socket, method),
    });

/// Id of the last request for [method] that the client sent.
int _lastId(FakeWebSocketConnection socket, String method) =>
    (socket.sentJson.lastWhere(
              (m) => (m! as Map<String, dynamic>)['method'] == method,
            )!
            as Map<String, dynamic>)['id']
        as int;
