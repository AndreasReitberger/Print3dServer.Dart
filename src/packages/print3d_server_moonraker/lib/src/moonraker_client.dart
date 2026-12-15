import 'dart:async';
import 'dart:typed_data';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    hide packageName, packageVersion;
import 'package:http/http.dart' as http;
import 'package:print3d_server_core/print3d_server_core.dart'
    hide packageName, packageVersion;
import 'package:print3d_server_moonraker/src/moonraker_parsing.dart';
import 'package:print3d_server_moonraker/src/moonraker_session.dart';
import 'package:print3d_server_moonraker/src/package_info.dart';

/// Moonraker connector (Klipper with Mainsail or Fluidd).
///
/// Authentication follows [ServerConnection.authKind]:
/// - `none`: trusted clients (the usual LAN setup),
/// - `apiKey`: `credentials.apiKey` in `X-Api-Key`,
/// - `login`: JWT login with `connection.username` and
///   `credentials.password`; tokens from `credentials.token` and
///   `refreshToken` are reused and refreshed when they expire.
///   `onTokensChanged` lets the app store new tokens.
///
/// Printer control ([PrintServerControl]) uses the print, G-code, upload
/// and webcam endpoints; heaters are Klipper objects (`extruder`,
/// `heater_bed`, `heater_generic <name>`).
final class MoonrakerClient implements PrintServerControl {
  /// Creates a client for [connection].
  ///
  /// [httpClient], [timeout] and [retry] are for tests and special setups.
  factory(
    ServerConnection connection,
    PrintServerCredentials credentials, {
    http.Client? httpClient,
    Duration timeout = const Duration(seconds: 15),
    RetryPolicy? retry,
    void Function(AuthTokens? tokens)? onTokensChanged,
    RestWebSocketConnector? webSocketConnector,
  }) {
    RestApiClient build(RestAuth? auth) => RestApiClient(
      baseUri: connection.baseUri,
      httpClient: httpClient,
      timeout: timeout,
      retry: retry,
      userAgent: '$packageName/$packageVersion',
      auth: auth,
    );

    final apiKey = credentials.apiKey;
    switch (connection.authKind) {
      case PrintServerAuthKind.apiKey when apiKey != null:
        return MoonrakerClient._(
          connection,
          build(ApiKeyAuth.header(apiKey, name: 'X-Api-Key')),
          webSocketConnector,
          apiKey: apiKey,
        );
      case PrintServerAuthKind.login:
        final session = build(null);
        final token = credentials.token;
        final auth = TokenRefreshAuth(
          tokens: token == null
              ? null
              : AuthTokens(
                  accessToken: token,
                  refreshToken: credentials.refreshToken,
                ),
          onTokensChanged: onTokensChanged,
          onRefresh: (current) => _refreshOrLogin(
            session,
            current,
            username: connection.username,
            password: credentials.password,
          ),
        );
        return MoonrakerClient._(
          connection,
          build(auth),
          webSocketConnector,
          session: session,
        );
      case _:
        return MoonrakerClient._(connection, build(null), webSocketConnector);
    }
  }

  new _(
    this.connection,
    this._rest,
    this._connector, {
    this._session,
    this._apiKey,
  });

  /// Klipper objects that `status` and `watch` read.
  static const _statusObjects = [
    'print_stats',
    'display_status',
    'heater_bed',
    'extruder',
  ];

  final RestApiClient _rest;
  final RestApiClient? _session;
  final RestWebSocketConnector? _connector;
  final String? _apiKey;
  var _closed = false;

  @override
  final ServerConnection connection;

  @override
  PrintServerType get type => PrintServerType.moonraker;

  @override
  Set<PrintServerCapability> get capabilities => const {
    PrintServerCapability.files,
    PrintServerCapability.fileMetadata,
    PrintServerCapability.thumbnails,
    PrintServerCapability.jobHistory,
    PrintServerCapability.status,
    PrintServerCapability.liveStatus,
    PrintServerCapability.download,
    PrintServerCapability.control,
    PrintServerCapability.webcam,
  };

  Future<T> _result<T>(String path, [Map<String, Object?>? query]) async =>
      MoonrakerParsing.result<T>(
        (await _rest.get(path, query: query)).ensureSuccess().json,
      );

  @override
  Future<ServerInfo> testConnection() => guardRest(() async {
    final server = await _result<Map<String, dynamic>>('server/info');
    String? hostname;
    if (server['klippy_connected'] == true) {
      final printer = await _result<Map<String, dynamic>>('printer/info');
      hostname = printer['hostname'] as String?;
    }
    return ServerInfo(
      type: type,
      name: hostname,
      version: server['moonraker_version'] as String?,
      apiVersion: server['api_version_string'] as String?,
    );
  });

  /// `print_stats`, or `null` while Klipper is not connected (`503`).
  Future<Map<String, dynamic>?> _query(List<String> objects) async {
    try {
      final result = await _result<Map<String, dynamic>>(
        'printer/objects/query',
        {for (final o in objects) o: ''},
      );
      return result['status'] as Map<String, dynamic>;
    } on RestServerException catch (e) {
      if (e.statusCode == 503) return null;
      rethrow;
    }
  }

  @override
  Future<List<RemotePrinter>> printers() => guardRest(() async {
    final status = await _query(['print_stats']);
    final stats = status?['print_stats'] as Map<String, dynamic>?;
    return [
      RemotePrinter(
        id: moonrakerPrinterId,
        name: connection.name,
        state: status == null
            ? PrinterState.offline
            : MoonrakerParsing.printerState(stats?['state'] as String?),
      ),
    ];
  });

  @override
  Future<List<RemoteFile>> files({String? printerId}) => guardRest(
    () async => MoonrakerParsing.files(
      await _result<List<dynamic>>('server/files/list', {'root': 'gcodes'}),
    ),
  );

  @override
  Future<SlicedFileMetadata?> fileMetadata(RemoteFile file) =>
      guardRest(() async {
        try {
          return MoonrakerParsing.metadata(
            await _result<Map<String, dynamic>>('server/files/metadata', {
              'filename': file.path,
            }),
            file.path,
          );
        } on RestNotFoundException {
          return null;
        }
      });

  @override
  Future<Uint8List> download(RemoteFile file) => guardRest(() async {
    final path = file.path.split('/').map(Uri.encodeComponent).join('/');
    final response = await _rest.download('server/files/gcodes/$path');
    return response.ensureSuccess().bodyBytes;
  });

  @override
  Future<Page<PrintJob>> jobHistory({
    String? printerId,
    DateTime? since,
    int limit = 50,
    String? cursor,
  }) => guardRest(() async {
    final start = int.tryParse(cursor ?? '') ?? 0;
    final result = await _result<Map<String, dynamic>>('server/history/list', {
      'limit': limit,
      'start': start,
      'order': 'desc',
      if (since != null) 'since': since.millisecondsSinceEpoch / 1000,
    });
    final jobs = [
      for (final j
          in (result['jobs'] as List<dynamic>).cast<Map<String, dynamic>>())
        MoonrakerParsing.job(j),
    ];
    final total = (result['count'] as num?)?.toInt();
    final next = start + jobs.length;
    final more = jobs.length == limit && (total == null || next < total);
    return Page(jobs, nextCursor: more ? '$next' : null, total: total);
  });

  /// Totals of the job history (jobs, times, filament).
  Future<MoonrakerHistoryTotals> historyTotals() => guardRest(() async {
    final result = await _result<Map<String, dynamic>>('server/history/totals');
    return MoonrakerHistoryTotals.fromJson(
      result['job_totals'] as Map<String, dynamic>,
    );
  });

  @override
  Future<PrinterStatus> status({String? printerId}) => guardRest(() async {
    final status = await _query(_statusObjects);
    if (status == null) {
      return const PrinterStatus(
        printerId: moonrakerPrinterId,
        state: PrinterState.offline,
      );
    }
    return MoonrakerParsing.status(status);
  });

  /// A persistent JSON-RPC session over `/websocket` for subscriptions,
  /// notifications and calls; see [MoonrakerSession].
  ///
  /// The session uses the authentication, certificate pinning and
  /// WebSocket connector of this client. Call [MoonrakerSession.connect]
  /// to open it and [MoonrakerSession.close] when done; closing the client
  /// does not close sessions.
  MoonrakerSession session({
    ReconnectPolicy? reconnect,
    Duration callTimeout = const Duration(seconds: 30),
  }) {
    final auth = _rest.auth;
    return MoonrakerSession(
      openSocket: () => RestWebSocket(
        uri: webSocketUri(connection.baseUri, 'websocket'),
        auth: auth,
        connector: _connector,
        reconnect: reconnect,
        certificateSha256: connection.pinnedCertificateSha256,
      ),
      apiKey: _apiKey,
      auth: auth,
      callTimeout: callTimeout,
    );
  }

  /// Live status over a [session] that is open while the stream is
  /// listened to.
  ///
  /// Subscribes to the status objects and merges `notify_status_update`
  /// changes. While Klipper is not connected the stream reports
  /// `offline`. After a reconnect the status is read again.
  @override
  Stream<PrinterStatus> watch({String? printerId}) {
    late final StreamController<PrinterStatus> controller;
    MoonrakerSession? current;

    void fail(Object error, [StackTrace? stackTrace]) {
      if (!controller.isClosed) controller.addError(error, stackTrace);
    }

    Future<void> start() async {
      final session = current = this.session();
      session.status.listen(
        (status) {
          if (controller.isClosed) return;
          controller.add(
            status.klippyReady
                ? MoonrakerParsing.status(status.objects)
                : const PrinterStatus(
                    printerId: moonrakerPrinterId,
                    state: PrinterState.offline,
                  ),
          );
        },
        onError: fail,
        onDone: () {
          if (!controller.isClosed) unawaited(controller.close());
        },
      );
      try {
        await session.connect();
        await session.subscribe({for (final o in _statusObjects) o: null});
      } on PrintServerException catch (error, stackTrace) {
        if (session.state == MoonrakerSessionState.closed) {
          fail(error, stackTrace);
          if (!controller.isClosed) await controller.close();
        }
        // Otherwise the session reconnects and subscribes again.
      }
    }

    controller = StreamController<PrinterStatus>(
      onListen: () => unawaited(start()),
      onCancel: () async => await current?.close(),
    );
    return controller.stream;
  }

  Future<void> _post(String path, [Map<String, Object?>? body]) async {
    (await _rest.post(
      path,
      body: body == null ? null : RestBody.json(body),
    )).ensureSuccess();
  }

  @override
  Future<void> startPrint(RemoteFile file) =>
      guardRest(() => _post('printer/print/start', {'filename': file.path}));

  @override
  Future<void> pause({String? printerId}) =>
      guardRest(() => _post('printer/print/pause'));

  @override
  Future<void> resume({String? printerId}) =>
      guardRest(() => _post('printer/print/resume'));

  @override
  Future<void> cancel({String? printerId}) =>
      guardRest(() => _post('printer/print/cancel'));

  @override
  Future<RemoteFile> upload(
    String path,
    Uint8List bytes, {
    String? printerId,
    bool startPrint = false,
  }) => guardRest(() async {
    final slash = path.lastIndexOf('/');
    final folder = slash < 0 ? '' : path.substring(0, slash);
    final name = path.substring(slash + 1);
    final response = await _rest.upload(
      'server/files/upload',
      files: [RestFile.bytes('file', bytes, filename: name)],
      fields: {
        'root': 'gcodes',
        if (folder.isNotEmpty) 'path': folder,
        if (startPrint) 'print': 'true',
      },
    );
    final json = response.ensureSuccess().json! as Map<String, dynamic>;
    final item = (json['result'] ?? json) as Map<String, dynamic>;
    final stored =
        (item['item'] as Map<String, dynamic>?)?['path'] as String? ?? path;
    return RemoteFile(
      path: stored,
      name: stored.split('/').last,
      size: bytes.length,
      group: folder.isEmpty ? null : folder,
    );
  });

  @override
  Future<void> sendGcode(String gcode, {String? printerId}) =>
      guardRest(() => _post('printer/gcode/script', {'script': gcode}));

  @override
  Future<void> setTemperature(
    String heater,
    double target, {
    String? printerId,
  }) {
    checkTargetTemperature(target);
    final name = MoonrakerParsing.heaterName(heater);
    return sendGcode(
      'SET_HEATER_TEMPERATURE HEATER=$name '
      'TARGET=${target.toStringAsFixed(1)}',
    );
  }

  @override
  Future<void> setFanSpeed(double speed, {String? printerId}) =>
      sendGcode('M106 S${fanSpeedToPwm(speed)}');

  @override
  Future<List<Webcam>> webcams({String? printerId}) => guardRest(() async {
    final result = await _result<Map<String, dynamic>>('server/webcams/list');
    return MoonrakerParsing.webcams(result, connection.baseUri);
  });

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _rest.close();
    _session?.close();
  }

  static Future<AuthTokens?> _refreshOrLogin(
    RestApiClient session,
    AuthTokens? current, {
    required String? username,
    required String? password,
  }) async {
    final refreshToken = current?.refreshToken;
    if (refreshToken != null) {
      final response = await session.post(
        'access/refresh_jwt',
        body: RestBody.json({'refresh_token': refreshToken}),
      );
      if (response.isSuccess) {
        final result = MoonrakerParsing.result<Map<String, dynamic>>(
          response.json,
        );
        return AuthTokens(
          accessToken: result['token'] as String,
          refreshToken: refreshToken,
        );
      }
    }
    if (username == null || password == null) return null;
    final response = await session.post(
      'access/login',
      body: RestBody.json({
        'username': username,
        'password': password,
        'source': 'moonraker',
      }),
    );
    if (!response.isSuccess) return null;
    final result = MoonrakerParsing.result<Map<String, dynamic>>(response.json);
    return AuthTokens(
      accessToken: result['token'] as String,
      refreshToken: result['refresh_token'] as String?,
    );
  }
}
