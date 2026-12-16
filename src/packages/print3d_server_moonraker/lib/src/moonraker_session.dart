import 'dart:async';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    hide packageName, packageVersion;
import 'package:print3d_server_core/print3d_server_core.dart'
    hide packageName, packageVersion;
import 'package:print3d_server_moonraker/src/klippy_state.dart';
import 'package:print3d_server_moonraker/src/moonraker_parsing.dart';
import 'package:print3d_server_moonraker/src/package_info.dart';

/// Connection state of a [MoonrakerSession].
enum MoonrakerSessionState {
  /// Not connected yet; call [MoonrakerSession.connect].
  idle,

  /// The WebSocket is being opened or the connection identified.
  connecting,

  /// Connected and identified; calls and subscriptions work.
  ready,

  /// The connection was lost and is being opened again. Pending calls
  /// failed; the subscription is renewed when the session is ready again.
  reconnecting,

  /// Closed by [MoonrakerSession.close], after giving up reconnecting or
  /// after the server rejected the identification.
  closed,
}

/// A JSON-RPC notification sent by Moonraker, for example
/// `notify_gcode_response` or `notify_filelist_changed`.
final class MoonrakerNotification {
  /// Creates a notification.
  const new(this.method, [this.params = const []]);

  /// Name of the notification, for example `notify_klippy_ready`.
  final String method;

  /// Positional parameters, empty for notifications without parameters.
  final List<Object?> params;

  @override
  String toString() => 'MoonrakerNotification($method)';
}

/// Printer object status of a [MoonrakerSession] subscription.
final class MoonrakerStatus {
  /// Creates a status.
  const new({
    required this.klippyReady,
    required this.objects,
    this.snapshot = false,
    this.klippyState = KlippyState.unknown,
    this.klippyMessage,
  });

  /// Klippy's state: from the subscription, the `webhooks` object (if
  /// subscribed) and Klippy notifications.
  final KlippyState klippyState;

  /// Klipper's message for [klippyState], for example the reason of a
  /// shutdown.
  final String? klippyMessage;

  /// Whether Klipper is connected and ready. While it is not, [objects]
  /// is empty.
  final bool klippyReady;

  /// Merged state per printer object, for example
  /// `objects['extruder']?['temperature']`. Unmodifiable.
  final Map<String, Map<String, dynamic>> objects;

  /// Whether this status is a complete snapshot (after subscribing or
  /// reconnecting) rather than the result of a partial update.
  final bool snapshot;

  @override
  String toString() =>
      'MoonrakerStatus(klippyReady: $klippyReady, ${objects.keys})';
}

/// A persistent JSON-RPC 2.0 connection to Moonraker (`/websocket`).
///
/// One session per server is meant to be shared by everything that needs
/// live data: the printer object subscription ([status]), Moonraker
/// notifications ([notifications]) and JSON-RPC calls ([call]).
///
/// ```dart
/// final session = client.session();
/// session.status.listen((s) => print(s.objects['extruder']));
/// await session.connect();
/// await session.subscribe({'extruder': null, 'print_stats': null});
/// final info = await session.call('server.info');
/// await session.close();
/// ```
///
/// After connecting, the session identifies itself
/// (`server.connection.identify`) with the API key or the access token of
/// the client. A rejected access token is refreshed once (`login`
/// connections). Lost connections are reopened by the underlying
/// [RestWebSocket]; the session then identifies again and renews the
/// subscription, so [status] receives a fresh snapshot.
///
/// Calls throw [PrintServerException]s. Calls that are pending when the
/// connection is lost fail with kind `unreachable` and are not repeated:
/// the caller decides whether a command may be sent again.
final class MoonrakerSession {
  /// Creates a session; prefer `MoonrakerClient.session`.
  ///
  /// `openSocket` creates (but does not connect) the WebSocket; `apiKey`
  /// and `auth` identify the connection.
  new({
    required this._openSocket,
    this._apiKey,
    this._auth,
    this.callTimeout = const Duration(seconds: 30),
  });

  /// Maximum time a [call] waits for its answer.
  final Duration callTimeout;

  final RestWebSocket Function() _openSocket;
  final String? _apiKey;
  final RestAuth? _auth;

  RestWebSocket? _socket;
  StreamSubscription<Object?>? _messages;
  StreamSubscription<RestWebSocketState>? _socketStates;

  final _states = StreamController<MoonrakerSessionState>.broadcast();
  final _status = StreamController<MoonrakerStatus>.broadcast();
  final _notifications = StreamController<MoonrakerNotification>.broadcast();

  final _pending = <int, Completer<Object?>>{};
  var _nextId = 0;
  MoonrakerSessionState _state = MoonrakerSessionState.idle;
  Completer<void> _ready = Completer<void>();
  int? _connectionId;

  Map<String, List<String>?>? _objects;
  final _objectState = <String, Map<String, dynamic>>{};
  var _klippyReady = false;
  KlippyState _klippyState = KlippyState.unknown;
  String? _klippyMessage;
  var _subscribeGeneration = 0;

  /// Current state.
  MoonrakerSessionState get state => _state;

  /// State changes.
  Stream<MoonrakerSessionState> get states => _states.stream;

  /// Whether calls can be sent.
  bool get isReady => _state == MoonrakerSessionState.ready;

  /// Moonraker's id of the current connection (from the identification),
  /// `null` while not ready.
  int? get connectionId => _connectionId;

  /// Merged printer object status of the [subscribe]d objects.
  ///
  /// A snapshot follows every (re)subscription, then each
  /// `notify_status_update` yields the merged status. While Klipper is not
  /// ready the status has `klippyReady == false`. Errors (for example
  /// invalid messages) are reported as [PrintServerException]s without
  /// ending the stream.
  Stream<MoonrakerStatus> get status => _status.stream;

  /// All `notify_*` messages of the server.
  Stream<MoonrakerNotification> get notifications => _notifications.stream;

  /// Opens the connection and waits until it is identified.
  ///
  /// Throws a [PrintServerException] if the server is unreachable or
  /// rejects the identification; the session is closed then.
  Future<void> connect() async {
    if (_state != MoonrakerSessionState.idle) {
      throw StateError('MoonrakerSession.connect() was already called');
    }
    _setState(MoonrakerSessionState.connecting);
    final socket = _socket = _openSocket();
    _messages = socket.json.listen(_onMessage, onError: _onSocketError);
    _socketStates = socket.states.listen(_onSocketState);
    try {
      await socket.connect();
    } on RestException catch (e) {
      await close();
      throw e.toPrintServerException();
    }
    await _ready.future;
  }

  /// Calls the JSON-RPC [method] and returns its `result`.
  ///
  /// Waits until the session is ready. Throws a [PrintServerException]:
  /// the server's error (kind from its code), `timeout` after
  /// [callTimeout], `unreachable` if the connection is lost or the session
  /// is closed.
  Future<Object?> call(String method, [Map<String, Object?>? params]) async {
    if (_state == MoonrakerSessionState.closed) throw _closedError();
    if (!isReady) await _ready.future.timeout(callTimeout, onTimeout: _late);
    return await _send(method, params);
  }

  /// Subscribes to printer [objects] (`null` for all fields of an object,
  /// otherwise the field names) and returns the first snapshot.
  ///
  /// Moonraker replaces the subscription of a connection on every call, so
  /// [objects] is the complete set. The set is kept and renewed after
  /// reconnects and when Klipper becomes ready again. While Klipper is not
  /// ready the returned status has `klippyReady == false`.
  Future<MoonrakerStatus> subscribe(Map<String, List<String>?> objects) async {
    _objects = Map.unmodifiable(objects);
    if (_state == MoonrakerSessionState.closed) throw _closedError();
    if (!isReady) await _ready.future.timeout(callTimeout, onTimeout: _late);
    return await _subscribeNow();
  }

  /// Closes the connection; pending calls fail. The session cannot be
  /// opened again.
  Future<void> close() async {
    if (_state == MoonrakerSessionState.closed) return;
    _setState(MoonrakerSessionState.closed);
    _failPending(_closedError());
    if (!_ready.isCompleted) {
      _ready.completeError(_closedError());
      // Nobody may be waiting for it.
      unawaited(_ready.future.then((_) {}, onError: (_) {}));
    }
    await _socketStates?.cancel();
    await _messages?.cancel();
    await _socket?.close();
    // Not awaited: a paused listener would delay the done events.
    unawaited(_states.close());
    unawaited(_status.close());
    unawaited(_notifications.close());
  }

  Future<MoonrakerStatus> _subscribeNow() async {
    final objects = _objects;
    if (objects == null) return _currentStatus();
    // Only the answer to the newest request counts; Moonraker replaces
    // the subscription with every request.
    final generation = ++_subscribeGeneration;
    Map<String, dynamic>? result;
    var ready = true;
    String? failure;
    try {
      final answer = await _send('printer.objects.subscribe', {
        'objects': objects,
      });
      result = answer is Map<String, dynamic> ? answer : null;
    } on PrintServerException catch (e) {
      // 503 while Klipper is not connected; renewed on klippy ready.
      if (e.kind == PrintServerErrorKind.unreachable ||
          e.kind == PrintServerErrorKind.timeout) {
        rethrow;
      }
      ready = false;
      failure = e.message;
    }
    if (generation != _subscribeGeneration) return _currentStatus();
    _klippyReady = ready;
    _objectState.clear();
    if (result != null) {
      MoonrakerParsing.mergeStatus(_objectState, result['status']);
    }
    if (ready) {
      _klippyState = KlippyState.ready;
      _klippyMessage = null;
      _readWebhooks();
    } else {
      _klippyState = KlippyState.disconnected;
      _klippyMessage = failure;
    }
    final status = _currentStatus(snapshot: true);
    _emitStatus(status);
    return status;
  }

  MoonrakerStatus _currentStatus({bool snapshot = false}) => MoonrakerStatus(
    klippyReady: _klippyReady,
    objects: Map.unmodifiable({
      for (final MapEntry(:key, :value) in _objectState.entries)
        key: Map<String, dynamic>.unmodifiable(value),
    }),
    snapshot: snapshot,
    klippyState: _klippyState,
    klippyMessage: _klippyMessage,
  );

  /// Takes Klippy's state and message from a subscribed `webhooks` object.
  void _readWebhooks() {
    final webhooks = _objectState['webhooks'];
    if (webhooks == null) return;
    if (webhooks.containsKey('state')) {
      _klippyState = KlippyState.fromName(webhooks['state']);
    }
    final message = webhooks['state_message'];
    if (message is String) _klippyMessage = message.isEmpty ? null : message;
  }

  /// Reads the message of a shutdown (Klipper still answers queries).
  Future<void> _readShutdownMessage() async {
    try {
      final result = await _send('printer.objects.query', {
        'objects': {'webhooks': null},
      });
      if (result is! Map<String, dynamic> ||
          _klippyState != KlippyState.shutdown) {
        return;
      }
      final webhooks =
          (result['status'] as Map<String, dynamic>?)?['webhooks']
              as Map<String, dynamic>?;
      final message = webhooks?['state_message'];
      if (message is String && message.isNotEmpty) {
        _klippyMessage = message;
        _emitStatus(_currentStatus(snapshot: true));
      }
    } on PrintServerException {
      // The message is optional.
    }
  }

  void _emitStatus(MoonrakerStatus status) {
    if (!_status.isClosed) _status.add(status);
  }

  Future<Object?> _send(String method, Map<String, Object?>? params) {
    final socket = _socket;
    if (socket == null || !socket.isConnected) {
      return Future.error(_lostError());
    }
    final id = ++_nextId;
    final completer = _pending[id] = Completer<Object?>();
    socket.send({
      'jsonrpc': '2.0',
      'method': method,
      'params': ?params,
      'id': id,
    });
    return completer.future.timeout(
      callTimeout,
      onTimeout: () {
        _pending.remove(id);
        throw PrintServerException(
          PrintServerErrorKind.timeout,
          message: 'No answer to $method',
        );
      },
    );
  }

  void _onSocketState(RestWebSocketState socketState) {
    switch (socketState) {
      case RestWebSocketState.connected:
        _setState(MoonrakerSessionState.connecting);
        unawaited(_identify());
      case RestWebSocketState.reconnecting:
        _connectionId = null;
        _failPending(_lostError());
        if (_ready.isCompleted) _ready = Completer<void>();
        _setState(MoonrakerSessionState.reconnecting);
      case RestWebSocketState.closed:
        unawaited(close());
      case RestWebSocketState.idle || RestWebSocketState.connecting:
        break;
    }
  }

  Future<void> _identify({bool refreshed = false}) async {
    final auth = _auth;
    var triedRefresh = refreshed;
    if (auth is TokenRefreshAuth && auth.tokens == null && !triedRefresh) {
      await auth.refresh();
      triedRefresh = true;
    }
    final Object? result;
    try {
      result = await _send('server.connection.identify', {
        'client_name': packageName,
        'version': packageVersion,
        'type': 'other',
        'url': 'https://github.com/AndreasReitberger/Print3dServer.Dart',
        'api_key': ?_apiKey,
        'access_token': ?(auth is TokenRefreshAuth
            ? auth.tokens?.accessToken
            : null),
      });
    } on PrintServerException catch (e) {
      if (e.kind == PrintServerErrorKind.unreachable ||
          e.kind == PrintServerErrorKind.timeout) {
        // The socket reconnects and identifies again; connect() keeps
        // waiting unless the session is closed.
        return;
      }
      if (auth is TokenRefreshAuth && !triedRefresh && await auth.refresh()) {
        return await _identify(refreshed: true);
      }
      final error = PrintServerException(
        PrintServerErrorKind.unauthorized,
        message: 'Moonraker rejected the WebSocket identification',
        cause: e,
      );
      if (!_ready.isCompleted) _ready.completeError(error);
      if (!_status.isClosed) _status.addError(error);
      await close();
      return;
    }
    if (result is Map<String, dynamic>) {
      _connectionId = (result['connection_id'] as num?)?.toInt();
    }
    _setState(MoonrakerSessionState.ready);
    if (!_ready.isCompleted) _ready.complete();
    if (_objects != null) {
      unawaited(_subscribeNow().then((_) {}, onError: (_) {}));
    }
  }

  void _onMessage(Object? json) {
    if (json is! Map<String, dynamic>) return;
    switch (json) {
      case {'id': final int id, 'result': final Object? result}:
        _pending.remove(id)?.complete(result);
      case {'id': final int id, 'error': final Object? error}:
        _pending.remove(id)?.completeError(_rpcError(error));
      case {'method': final String method}:
        final params = json['params'];
        _onNotification(
          MoonrakerNotification(
            method,
            params is List<Object?> ? List.unmodifiable(params) : const [],
          ),
        );
    }
  }

  void _onNotification(MoonrakerNotification notification) {
    switch (notification) {
      case MoonrakerNotification(
            method: 'notify_status_update',
            params: [final Object? changes, ...],
          )
          when _klippyReady && _objects != null:
        MoonrakerParsing.mergeStatus(_objectState, changes);
        if (changes is Map<String, dynamic> && changes['webhooks'] != null) {
          _readWebhooks();
        }
        _emitStatus(_currentStatus());
      case MoonrakerNotification(method: 'notify_klippy_ready'):
        if (_objects == null) {
          _klippyState = KlippyState.ready;
          _klippyMessage = null;
        } else if (isReady) {
          unawaited(_subscribeNow().then((_) {}, onError: (_) {}));
        }
      case MoonrakerNotification(
        method: 'notify_klippy_disconnected' || 'notify_klippy_shutdown',
      ):
        final shutdown = notification.method == 'notify_klippy_shutdown';
        _klippyReady = false;
        _klippyState = shutdown
            ? KlippyState.shutdown
            : KlippyState.disconnected;
        _klippyMessage = null;
        _objectState.clear();
        if (_objects != null) _emitStatus(_currentStatus(snapshot: true));
        if (shutdown && isReady) unawaited(_readShutdownMessage());
    }
    if (!_notifications.isClosed) _notifications.add(notification);
  }

  void _onSocketError(Object error, StackTrace stackTrace) {
    if (_status.isClosed) return;
    _status.addError(
      error is RestException
          ? error.toPrintServerException()
          : PrintServerException(
              PrintServerErrorKind.badResponse,
              message: 'Unexpected WebSocket message',
              cause: error,
            ),
      stackTrace,
    );
  }

  void _failPending(PrintServerException error) {
    final pending = [..._pending.values];
    _pending.clear();
    for (final completer in pending) {
      completer.completeError(error);
    }
  }

  Never _late() => throw const PrintServerException(
    PrintServerErrorKind.timeout,
    message: 'Moonraker session not ready',
  );

  void _setState(MoonrakerSessionState state) {
    if (_state == state || _states.isClosed) return;
    _state = state;
    _states.add(state);
  }

  static PrintServerException _closedError() => const PrintServerException(
    PrintServerErrorKind.unreachable,
    message: 'Moonraker session closed',
  );

  static PrintServerException _lostError() => const PrintServerException(
    PrintServerErrorKind.unreachable,
    message: 'Moonraker connection lost',
  );

  // Moonraker uses HTTP status codes as JSON-RPC error codes.
  static PrintServerException _rpcError(Object? error) {
    final code = error is Map<String, dynamic>
        ? (error['code'] as num?)?.toInt()
        : null;
    final message = error is Map<String, dynamic>
        ? error['message'] as String?
        : null;
    return PrintServerException(
      switch (code) {
        401 => PrintServerErrorKind.unauthorized,
        403 => PrintServerErrorKind.forbidden,
        404 || -32601 => PrintServerErrorKind.notFound,
        409 => PrintServerErrorKind.conflict,
        _ => PrintServerErrorKind.server,
      },
      message: message,
      statusCode: code,
    );
  }
}
