import 'dart:async';

import 'package:ar_rest_api_client/testing.dart';
import 'package:async/async.dart';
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
    baseUri: Uri.parse('https://farm.local:3344'),
  );
  final noHttp = MockClient(
    (request) async => fail('unexpected request ${request.url}'),
  );

  late FakeWebSocketServer server;

  setUp(() => server = FakeWebSocketServer());

  RepetierClient client({Duration interval = const Duration(hours: 1)}) =>
      RepetierClient(
        connection,
        const PrintServerCredentials(apiKey: 'fake-api-key'),
        httpClient: noHttp,
        webSocketConnector: server.connect,
        liveStatusInterval: interval,
      );

  Map<String, Object?> printerList({bool online = true, String? job}) => {
    'callback_id': 1,
    'data': [
      {'slug': 'other', 'name': 'Other', 'online': 1, 'active': true},
      {
        'slug': 'mk3',
        'name': 'MK3',
        'online': online ? 1 : 0,
        'active': true,
        'job': job ?? 'none',
        'done': job == null ? 0 : 50.0,
        'printTime': 3600.0,
        'printedTimeComp': 1800.0,
        'paused': false,
      },
    ],
  };

  Map<String, Object?> stateList() => {
    'callback_id': 2,
    'data': {
      'mk3': {
        'extruder': [
          {'tempRead': 210.5, 'tempSet': 210.0},
        ],
        'heatedBeds': [
          {'tempRead': 59.8, 'tempSet': 60.0},
        ],
      },
    },
  };

  test('offers liveStatus', () {
    expect(client().capabilities, contains(PrintServerCapability.liveStatus));
  });

  test('asks for the printer list and state of the watched printer', () async {
    final repetier = client();
    final statuses = StreamQueue(repetier.watch(printerId: 'mk3'));
    final socket = await _connect(server, statuses);
    expect(socket.uri.path, '/socket/');
    expect(socket.uri.scheme, 'wss');
    expect(socket.uri.queryParameters['apikey'], 'fake-api-key');
    expect(socket.sentJson.single, containsPair('action', 'listPrinter'));

    socket.push(printerList(job: 'benchy.gcode'));
    await pumpEventQueue();
    expect(socket.sentJson.last, {
      'action': 'stateList',
      'data': <String, Object?>{},
      'printer': 'mk3',
      'callback_id': 2,
    });
    socket.push(stateList());
    final status = await statuses.next;
    expect(status.printerId, 'mk3');
    expect(status.state, PrinterState.printing);
    expect(status.fileName, 'benchy.gcode');
    expect(status.progress, 0.5);
    expect(status.remaining, const Duration(minutes: 30));
    expect(status.temperatures, isNotEmpty);

    socket.push({
      'callback_id': -1,
      'data': [
        {'event': 'temp', 'printer': 'mk3', 'data': <String, Object?>{}},
        {'event': 'jobFinished', 'printer': 'mk3', 'data': <String, Object?>{}},
      ],
    });
    await pumpEventQueue();
    expect(socket.sentJson.last, containsPair('action', 'listPrinter'));

    socket.push(printerList(online: false));
    expect((await statuses.next).state, PrinterState.offline);

    await statuses.cancel(immediate: true);
    expect(socket.isClosed, isTrue);
    await repetier.close();
  });

  test('watches the first printer without printerId', () async {
    final statuses = StreamQueue(client().watch());
    final socket = await _connect(server, statuses);
    socket.push(printerList());
    await pumpEventQueue();
    expect(socket.sentJson.last, containsPair('printer', 'other'));
    await statuses.cancel(immediate: true);
  });

  test('polls the printer list as keep-alive', () async {
    final statuses = StreamQueue(
      client(interval: const Duration(milliseconds: 20)).watch(),
    );
    final socket = await _connect(server, statuses);
    await Future<void>.delayed(const Duration(milliseconds: 70));
    expect(
      socket.sentJson.where((m) => (m! as Map)['action'] == 'listPrinter'),
      hasLength(greaterThan(2)),
    );
    await statuses.cancel(immediate: true);
  });

  test('reports an unknown printer as notFound', () async {
    final statuses = StreamQueue(client().watch(printerId: 'nope'));
    final socket = await _connect(server, statuses);
    socket.push(printerList());
    await expectLater(
      statuses.next,
      throwsPrintServerException(PrintServerErrorKind.notFound),
    );
    await statuses.cancel(immediate: true);
  });

  test('reports an error body as unauthorized', () async {
    final statuses = StreamQueue(client().watch());
    final socket = await _connect(server, statuses);
    socket.push({
      'callback_id': 1,
      'data': {'error': 'Authorization required'},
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
