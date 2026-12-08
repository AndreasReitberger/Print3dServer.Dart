import 'dart:typed_data';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    hide packageName, packageVersion;
import 'package:http/http.dart' as http;
import 'package:print3d_server_core/print3d_server_core.dart'
    hide packageName, packageVersion;
import 'package:print3d_server_octoprint/src/octoprint_parsing.dart';
import 'package:print3d_server_octoprint/src/package_info.dart';

/// OctoPrint connector (OctoPrint 1.10 and newer).
///
/// Authenticates with an API key or application key in `X-Api-Key`; use
/// `OctoPrintAppKeys` to let the user approve a key in the OctoPrint UI.
/// OctoPrint has no job history in its core API, so `jobHistory` is not
/// offered.
final class OctoPrintClient implements PrintServerClient {
  /// Creates a client for [connection] with `credentials.apiKey`.
  ///
  /// [httpClient], [timeout] and [retry] are for tests and special setups.
  new(
    this.connection,
    PrintServerCredentials credentials, {
    http.Client? httpClient,
    Duration timeout = const Duration(seconds: 15),
    RetryPolicy? retry,
    RestWebSocketConnector? webSocketConnector,
  }) : _connector = webSocketConnector,
       _rest = RestApiClient(
         baseUri: connection.baseUri,
         httpClient: httpClient,
         timeout: timeout,
         retry: retry,
         userAgent: '$packageName/$packageVersion',
         auth: credentials.apiKey == null
             ? null
             : ApiKeyAuth.header(credentials.apiKey!, name: 'X-Api-Key'),
       );

  final RestApiClient _rest;
  final RestWebSocketConnector? _connector;
  var _closed = false;

  @override
  final ServerConnection connection;

  @override
  PrintServerType get type => PrintServerType.octoprint;

  @override
  Set<PrintServerCapability> get capabilities => const {
    PrintServerCapability.files,
    PrintServerCapability.fileMetadata,
    PrintServerCapability.thumbnails,
    PrintServerCapability.status,
    PrintServerCapability.liveStatus,
    PrintServerCapability.download,
  };

  Future<Map<String, dynamic>> _getObject(String path) async =>
      (await _rest.get(path)).ensureSuccess().json! as Map<String, dynamic>;

  @override
  Future<ServerInfo> testConnection() => guardRest(() async {
    final version = await _getObject('api/version');
    final user = await _getObject('api/currentuser');
    return ServerInfo(
      type: type,
      name: version['text'] as String?,
      version: version['server'] as String?,
      apiVersion: version['api'] as String?,
      authenticated: user['name'] != null,
    );
  });

  /// `/api/printer`, or `null` while no printer is connected (`409`).
  Future<Map<String, dynamic>?> _printer() async {
    try {
      return await _getObject('api/printer');
    } on RestConflictException {
      return null;
    }
  }

  @override
  Future<List<RemotePrinter>> printers() => guardRest(() async {
    final printer = await _printer();
    return [
      RemotePrinter(
        id: octoPrintPrinterId,
        name: connection.name,
        state: printer == null
            ? PrinterState.offline
            : OctoPrintParsing.state(printer),
      ),
    ];
  });

  @override
  Future<List<RemoteFile>> files({String? printerId}) => guardRest(() async {
    final response = await _rest.get('api/files', query: {'recursive': true});
    return OctoPrintParsing.files(
      response.ensureSuccess().json! as Map<String, dynamic>,
    );
  });

  @override
  Future<SlicedFileMetadata?> fileMetadata(RemoteFile file) => guardRest(
    () async => OctoPrintParsing.metadata(
      await _getObject('api/files/${_location(file)}'),
    ),
  );

  @override
  Future<Uint8List> download(RemoteFile file) => guardRest(() async {
    final response = await _rest.get('downloads/files/${_location(file)}');
    return response.ensureSuccess().bodyBytes;
  });

  @override
  Future<Page<PrintJob>> jobHistory({
    String? printerId,
    DateTime? since,
    int limit = 50,
    String? cursor,
  }) async => throw const PrintServerException.unsupported(
    PrintServerCapability.jobHistory,
  );

  @override
  Future<PrinterStatus> status({String? printerId}) => guardRest(() async {
    final printer = await _printer();
    final job = await _getObject('api/job');
    return OctoPrintParsing.status(printer, job);
  });

  /// Live status over the push API (SockJS raw WebSocket
  /// `/sockjs/websocket`).
  ///
  /// Opens a passive session with `/api/login` (API key) and
  /// authenticates the socket with it; then maps the `current` and
  /// `history` messages. The socket is open only while the stream is
  /// listened to.
  @override
  Stream<PrinterStatus> watch({String? printerId}) {
    var temperatures = const <Temperature>[];
    return webSocketStream(
      open: () async {
        final session = await _login();
        return RestWebSocket(
          uri: webSocketUri(connection.baseUri, 'sockjs/websocket'),
          connector: _connector,
          commandsOnConnect: () => [
            {'auth': '${session.name}:${session.session}'},
          ],
        );
      },
      decode: (json, socket) {
        switch (json) {
          case {'current': final Map<String, dynamic> current} ||
              {'history': final Map<String, dynamic> current}:
            final temps = OctoPrintParsing.pushTemperatures(current);
            if (temps != null) temperatures = temps;
            return [OctoPrintParsing.pushStatus(current, temperatures)];
          case {'reauthRequired': _}:
            throw const PrintServerException(
              PrintServerErrorKind.unauthorized,
              message: 'OctoPrint requires a new login for the push API',
            );
        }
        return const [];
      },
    );
  }

  /// A passive login with the API key: user name and session for the
  /// push API.
  Future<({String name, String session})> _login() => guardRest(() async {
    final response = await _rest.post(
      'api/login',
      body: const RestBody.json({'passive': true}),
    );
    final json = response.ensureSuccess().json! as Map<String, dynamic>;
    final name = json['name'];
    final session = json['session'];
    if (name is! String || session is! String) {
      throw const PrintServerException(
        PrintServerErrorKind.unauthorized,
        message: 'OctoPrint returned no session for the push API',
      );
    }
    return (name: name, session: session);
  });

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _rest.close();
  }

  /// `<origin>/<path>` with each segment encoded.
  static String _location(RemoteFile file) => [
    file.serverId ?? 'local',
    ...file.path.split('/'),
  ].map(Uri.encodeComponent).join('/');
}
