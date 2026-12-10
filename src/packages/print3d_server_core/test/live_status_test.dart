import 'dart:async';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    hide packageName, packageVersion;
import 'package:ar_rest_api_client/testing.dart';
import 'package:print3d_server_contract/print3d_server_contract.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:test/test.dart';

void main() {
  group('webSocketUri', () {
    test('maps the scheme and keeps the base path', () {
      expect(
        webSocketUri(Uri.parse('https://host:8443/octoprint/'), '/sockjs/x'),
        Uri.parse('wss://host:8443/octoprint/sockjs/x'),
      );
      expect(
        webSocketUri(Uri.parse('http://host'), 'socket/', {'lang': 'en'}),
        Uri.parse('ws://host/socket/?lang=en'),
      );
    });
  });

  group('webSocketStream', () {
    late FakeWebSocketServer server;
    var opened = 0;

    setUp(() {
      server = FakeWebSocketServer();
      opened = 0;
    });

    Stream<int> numbers() => webSocketStream<int>(
      open: () async {
        opened++;
        return RestWebSocket(
          uri: Uri.parse('ws://host/socket'),
          connector: server.connect,
          reconnect: ReconnectPolicy.none,
        );
      },
      decode: (json, socket) => switch (json) {
        final int n => [n],
        final List<Object?> list => list.cast<int>(),
        _ => throw const FormatException('no number'),
      },
    );

    test('opens on listen, decodes and closes on cancel', () async {
      final stream = numbers();
      await pumpEventQueue();
      expect(opened, 0);

      final values = <int>[];
      final subscription = stream.listen(values.add);
      final socket = await server.onConnection.first;
      socket
        ..push(1)
        ..push('[2, 3]');
      await pumpEventQueue();
      expect(values, [1, 2, 3]);

      await subscription.cancel();
      expect(socket.isClosed, isTrue);
    });

    test('reports decode errors as badResponse and goes on', () async {
      final events = <Object>[];
      final subscription = numbers().listen(events.add, onError: events.add);
      final socket = await server.onConnection.first;
      socket
        ..push('"text"')
        ..push('{bad json')
        ..push(4);
      await pumpEventQueue();
      expect(events, [
        isPrintServerException(PrintServerErrorKind.badResponse),
        isPrintServerException(PrintServerErrorKind.badResponse),
        4,
      ]);
      await subscription.cancel();
    });

    test('reports a refused connection and ends', () async {
      server.refuseNext = 1;
      await expectLater(
        numbers(),
        emitsInOrder([
          emitsError(isPrintServerException(PrintServerErrorKind.unreachable)),
          emitsDone,
        ]),
      );
    });

    test('ends when the socket gives up', () async {
      final done = Completer<void>();
      numbers().listen(null, onDone: done.complete);
      final socket = await server.onConnection.first;
      await socket.drop();
      await done.future.timeout(const Duration(seconds: 2));
    });

    test('reports errors of open', () async {
      final stream = webSocketStream<int>(
        open: () async =>
            throw const PrintServerException(PrintServerErrorKind.unauthorized),
        decode: (_, _) => const [],
      );
      await expectLater(
        stream,
        emitsInOrder([
          emitsError(isPrintServerException(PrintServerErrorKind.unauthorized)),
          emitsDone,
        ]),
      );
    });
  });
}
