import 'dart:async';
import 'dart:convert';

import 'package:ar_rest_api_client/testing.dart';
import 'package:async/async.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_contract/print3d_server_contract.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_octoprint/print3d_server_octoprint.dart';
import 'package:test/test.dart';

void main() {
  final connection = ServerConnection(
    id: 'prusa',
    type: PrintServerType.octoprint,
    name: 'Prusa MK4',
    baseUri: Uri.parse('http://octopi.local'),
  );
  const credentials = PrintServerCredentials(apiKey: 'fake-api-key');

  late FakeWebSocketServer server;
  late List<http.Request> requests;

  setUp(() {
    server = FakeWebSocketServer();
    requests = [];
  });

  OctoPrintClient client({int loginStatus = 200}) => OctoPrintClient(
    connection,
    credentials,
    httpClient: MockClient((request) async {
      requests.add(request);
      expect(request.url.path, '/api/login');
      return http.Response(
        loginStatus == 200
            ? jsonEncode({'name': 'maker', 'session': 'fake-session'})
            : '{"error":"Forbidden"}',
        loginStatus,
        headers: {'content-type': 'application/json'},
      );
    }),
    webSocketConnector: server.connect,
  );

  Map<String, Object?> current({
    Map<String, bool> flags = const {'operational': true, 'printing': true},
    List<Map<String, Object?>> temps = const [],
  }) => {
    'current': {
      'state': {'text': 'Printing', 'flags': flags},
      'job': {
        'file': {'name': 'benchy.gcode', 'path': 'benchy.gcode'},
      },
      'progress': {'completion': 42.5, 'printTime': 900, 'printTimeLeft': 1200},
      'temps': temps,
    },
  };

  test('offers liveStatus', () {
    expect(client().capabilities, contains(PrintServerCapability.liveStatus));
  });

  test('logs in passively and authenticates the socket', () async {
    final octoprint = client();
    final stream = octoprint.watch();
    await pumpEventQueue();
    expect(requests, isEmpty, reason: 'nothing happens before listening');

    final statuses = StreamQueue(stream);
    final socket = await _connect(server, statuses);
    expect(requests.single.headers['x-api-key'], 'fake-api-key');
    expect(jsonDecode(requests.single.body), {'passive': true});
    expect(socket.uri.toString(), 'ws://octopi.local/sockjs/websocket');
    expect(socket.sentJson, [
      {'auth': 'maker:fake-session'},
    ]);

    socket
      ..push({
        'connected': {'version': '1.10.3'},
      })
      ..push(
        current(
          temps: [
            {
              'time': 1,
              'tool0': {'actual': 214.8, 'target': 215.0},
              'bed': {'actual': 60.0, 'target': 60.0},
            },
          ],
        ),
      );
    final first = await statuses.next;
    expect(first.state, PrinterState.printing);
    expect(first.fileName, 'benchy.gcode');
    expect(first.progress, 0.425);
    expect(first.remaining, const Duration(minutes: 20));
    expect(first.temperatures.map((t) => t.sensor), ['tool0', 'bed']);

    socket.push(current());
    final second = await statuses.next;
    expect(second.temperatures.map((t) => t.actual), [
      214.8,
      60.0,
    ], reason: 'messages without temps keep the last readings');

    socket.push(current(flags: const {}));
    final offline = await statuses.next;
    expect(offline.state, PrinterState.offline);
    expect(offline.temperatures, isEmpty);

    await statuses.cancel(immediate: true);
    expect(socket.isClosed, isTrue);
    await octoprint.close();
  });

  test('reports a rejected login as forbidden', () async {
    await expectLater(
      client(loginStatus: 403).watch(),
      emitsInOrder([
        emitsError(isPrintServerException(PrintServerErrorKind.forbidden)),
        emitsDone,
      ]),
    );
    expect(server.connections, isEmpty);
  });

  test('reports reauthRequired as unauthorized', () async {
    final statuses = StreamQueue(client().watch());
    final socket = await _connect(server, statuses);
    socket.push({
      'reauthRequired': {'reason': 'logout'},
    });
    await expectLater(
      statuses.next,
      throwsPrintServerException(PrintServerErrorKind.unauthorized),
    );
    await statuses.cancel(immediate: true);
  });
}

/// Starts listening to [statuses] and waits for the socket.
Future<FakeWebSocketConnection> _connect(
  FakeWebSocketServer server,
  StreamQueue<Object?> statuses,
) async {
  final connected = server.onConnection.first;
  unawaited(statuses.peek.then((_) {}, onError: (_) {}));
  final socket = await connected;
  await pumpEventQueue();
  return socket;
}
