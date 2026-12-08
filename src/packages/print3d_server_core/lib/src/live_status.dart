import 'dart:async';

import 'package:ar_rest_api_client/ar_rest_api_client.dart';
import 'package:print3d_server_core/src/exceptions.dart';
import 'package:print3d_server_core/src/rest_errors.dart';

/// The WebSocket URI for [path] below the path of [baseUri]
/// (`http` becomes `ws`, `https` becomes `wss`).
Uri webSocketUri(Uri baseUri, String path, [Map<String, String>? query]) {
  final base = baseUri.path.endsWith('/')
      ? baseUri.path.substring(0, baseUri.path.length - 1)
      : baseUri.path;
  return baseUri.replace(
    scheme: baseUri.scheme == 'https' ? 'wss' : 'ws',
    path: '$base/${path.startsWith('/') ? path.substring(1) : path}',
    queryParameters: query,
  );
}

/// A stream that opens a WebSocket when the first listener subscribes and
/// closes it when the listener cancels, so nothing runs in the background.
///
/// [open] creates (but does not connect) the socket; [decode] turns each
/// JSON message into zero or more values. Connection errors are reported
/// as [PrintServerException]s; the stream ends when the socket closes for
/// good (reconnects are handled by the socket).
Stream<T> webSocketStream<T>({
  required Future<RestWebSocket> Function() open,
  required Iterable<T> Function(Object? json, RestWebSocket socket) decode,
}) {
  RestWebSocket? socket;
  StreamSubscription<Object?>? messages;
  late final StreamController<T> controller;

  void fail(Object error, [StackTrace? stackTrace]) {
    if (controller.isClosed) return;
    controller.addError(
      error is RestException ? error.toPrintServerException() : error,
      stackTrace,
    );
  }

  Future<void> start() async {
    var connected = false;
    try {
      final opened = socket = await open();
      if (controller.isClosed) {
        await opened.close();
        return;
      }
      messages = opened.json.listen(
        (json) {
          try {
            decode(json, opened).forEach(controller.add);
          } on Object catch (error, stackTrace) {
            fail(
              error is PrintServerException
                  ? error
                  : PrintServerException(
                      PrintServerErrorKind.badResponse,
                      message: 'Unexpected live status message',
                      cause: error,
                    ),
              stackTrace,
            );
          }
        },
        onError: fail,
        onDone: () {
          // A failed first connect is reported below, before closing.
          if (connected && !controller.isClosed) {
            unawaited(controller.close());
          }
        },
      );
      await opened.connect();
      connected = true;
      if (opened.state == RestWebSocketState.closed && !controller.isClosed) {
        await controller.close();
      }
    } on Object catch (error, stackTrace) {
      fail(error, stackTrace);
      if (!controller.isClosed) await controller.close();
    }
  }

  controller = StreamController<T>(
    onListen: () => unawaited(start()),
    onCancel: () async {
      await messages?.cancel();
      await socket?.close();
    },
  );
  return controller.stream;
}
