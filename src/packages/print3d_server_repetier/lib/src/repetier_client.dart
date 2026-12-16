import 'dart:convert';
import 'dart:typed_data';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    hide packageName, packageVersion;
import 'package:http/http.dart' as http;
import 'package:print3d_server_core/print3d_server_core.dart'
    hide packageName, packageVersion;
import 'package:print3d_server_repetier/src/package_info.dart';
import 'package:print3d_server_repetier/src/repetier_parsing.dart';

/// Repetier-Server connector.
///
/// Authenticates with `credentials.apiKey` in the `x-api-key` header (the
/// documented alternative to the `apikey` query parameter, which proxies
/// may log). Models (files) are stored per printer; pass a printer slug as
/// `printerId`. Repetier-Server offers no job history in its API that this
/// connector uses yet, so `jobHistory` is not offered.
///
/// Printer control ([PrintServerControl]) uses the printer API actions
/// (`copyModel`, `stopJob`, `continueJob`, `send`, temperatures, fans) and
/// the model upload; heaters are `extruder0`, ..., `bed`, `bed1`, ... as
/// reported in the status.
final class RepetierClient implements PrintServerControl {
  /// Creates a client for [connection].
  ///
  /// [httpClient], [timeout] and [retry] are for tests and special setups.
  new(
    this.connection,
    PrintServerCredentials credentials, {
    http.Client? httpClient,
    Duration timeout = const Duration(seconds: 15),
    RetryPolicy? retry,
    RestWebSocketConnector? webSocketConnector,
    this.liveStatusInterval = const Duration(seconds: 3),
  }) : _connector = webSocketConnector,
       _apiKey = credentials.apiKey,
       _rest = RestApiClient(
         baseUri: connection.baseUri,
         httpClient: httpClient,
         timeout: timeout,
         retry: retry,
         userAgent: '$packageName/$packageVersion',
         auth: credentials.apiKey == null
             ? null
             : ApiKeyAuth.header(credentials.apiKey!),
       );

  final RestApiClient _rest;
  final RestWebSocketConnector? _connector;
  final String? _apiKey;
  var _closed = false;

  @override
  final ServerConnection connection;

  /// How often `watch` asks for progress and temperatures (Repetier-Server
  /// pushes events, but not the print progress).
  final Duration liveStatusInterval;

  @override
  PrintServerType get type => PrintServerType.repetier;

  @override
  Set<PrintServerCapability> get capabilities => const {
    PrintServerCapability.files,
    PrintServerCapability.fileMetadata,
    PrintServerCapability.thumbnails,
    PrintServerCapability.status,
    PrintServerCapability.liveStatus,
    PrintServerCapability.multiplePrinters,
    PrintServerCapability.control,
    PrintServerCapability.webcam,
  };

  Future<Object?> _get(String path, [Map<String, Object?>? query]) async {
    final json = (await _rest.get(path, query: query)).ensureSuccess().json;
    RepetierParsing.checkError(json);
    return json;
  }

  Future<Object?> _action(String slug, String action) =>
      _get('printer/api/${Uri.encodeComponent(slug)}', {'a': action});

  /// Runs a printer API action that changes something (POST).
  Future<Object?> _command(
    String slug,
    String action, [
    Map<String, Object?> data = const {},
  ]) async {
    final response = await _rest.post(
      'printer/api/${Uri.encodeComponent(slug)}',
      query: {'a': action, 'data': jsonEncode(data)},
    );
    final json = response.ensureSuccess().json;
    RepetierParsing.checkError(json);
    return json;
  }

  @override
  Future<ServerInfo> testConnection() => guardRest(() async {
    // /printer/info works without a key; /printer/list checks it.
    final info = (await _get('printer/info'))! as Map<String, dynamic>;
    await _get('printer/list');
    return ServerInfo(
      type: type,
      name: (info['servername'] ?? info['name']) as String?,
      version: info['version'] as String?,
    );
  });

  Future<List<Map<String, dynamic>>> _printerList() async =>
      RepetierParsing.list(await _get('printer/list'));

  @override
  Future<List<RemotePrinter>> printers() => guardRest(
    () async => [
      for (final p in await _printerList()) RepetierParsing.printer(p),
    ],
  );

  Future<String> _slug(String? printerId) async {
    if (printerId != null) return printerId;
    final printers = await _printerList();
    if (printers.isEmpty) {
      throw const PrintServerException(
        PrintServerErrorKind.notFound,
        message: 'No printer configured',
      );
    }
    return printers.first['slug'] as String;
  }

  Future<List<Map<String, dynamic>>> _models(String slug) async =>
      RepetierParsing.list(await _action(slug, 'listModels'));

  @override
  Future<List<RemoteFile>> files({String? printerId}) => guardRest(() async {
    final slug = await _slug(printerId);
    return [
      for (final m in await _models(slug)) RepetierParsing.model(m, slug),
    ];
  });

  @override
  Future<SlicedFileMetadata?> fileMetadata(RemoteFile file) =>
      guardRest(() async {
        final slug = await _slug(file.printerId);
        for (final model in await _models(slug)) {
          if ('${model['id']}' == file.serverId) {
            return RepetierParsing.metadata(model, slug);
          }
        }
        return null;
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
    final printers = await _printerList();
    final slug = printerId ?? printers.firstOrNull?['slug'] as String?;
    final printer = printers.where((p) => p['slug'] == slug).firstOrNull;
    if (slug == null || printer == null) {
      throw PrintServerException(
        PrintServerErrorKind.notFound,
        message: 'Unknown printer $printerId',
      );
    }
    Map<String, dynamic>? state;
    if (RepetierParsing.state(printer) != PrinterState.offline) {
      final states =
          (await _action(slug, 'stateList'))! as Map<String, dynamic>;
      state = states[slug] as Map<String, dynamic>?;
    }
    return RepetierParsing.status(printer, state);
  });

  /// Live status over the WebSocket (`/socket/`).
  ///
  /// Asks for `listPrinter` every [liveStatusInterval] (which also keeps
  /// the connection alive) and right after job events, then for the
  /// `stateList` of the printer while it is online. Without [printerId]
  /// the first printer is watched. The socket is open only while the
  /// stream is listened to.
  ///
  /// Browsers cannot send headers on a WebSocket handshake, so the API key
  /// goes into the `apikey` query parameter here.
  @override
  Stream<PrinterStatus> watch({String? printerId}) {
    var slug = printerId;
    Map<String, dynamic>? printer;
    Map<String, Object?> request(String action, [String target = '']) => {
      'action': action,
      'data': const <String, Object?>{},
      'printer': target,
      'callback_id': action == 'listPrinter' ? _listPrinterId : _stateListId,
    };
    final apiKey = _apiKey;
    return webSocketStream(
      open: () async => RestWebSocket(
        uri: webSocketUri(connection.baseUri, 'socket/'),
        auth: apiKey == null ? null : ApiKeyAuth.query(apiKey),
        connector: _connector,
        pingInterval: liveStatusInterval,
        pingMessage: () => request('listPrinter'),
        commandsOnConnect: () => [request('listPrinter')],
      ),
      decode: (json, socket) {
        if (json is! Map<String, dynamic>) return const [];
        final data = json['data'];
        RepetierParsing.checkError(data);
        switch (json['callback_id']) {
          case _listPrinterId:
            final printers = RepetierParsing.list(data);
            slug ??= printers.firstOrNull?['slug'] as String?;
            printer = printers.where((p) => p['slug'] == slug).firstOrNull;
            final current = printer;
            if (current == null) {
              throw PrintServerException(
                PrintServerErrorKind.notFound,
                message: 'Unknown printer $printerId',
              );
            }
            if (RepetierParsing.state(current) == PrinterState.offline) {
              return [RepetierParsing.status(current, null)];
            }
            socket.send(request('stateList', slug!));
          case _stateListId when data is Map<String, dynamic>:
            final current = printer;
            if (current == null) return const [];
            return [
              RepetierParsing.status(
                current,
                data[slug] as Map<String, dynamic>?,
              ),
            ];
          case -1 when RepetierParsing.hasJobEvent(data, slug):
            socket.send(request('listPrinter'));
        }
        return const [];
      },
    );
  }

  static const _listPrinterId = 1;
  static const _stateListId = 2;

  @override
  Future<void> startPrint(RemoteFile file) => guardRest(() async {
    final id = int.tryParse(file.serverId ?? '');
    if (id == null) {
      throw ArgumentError.value(file, 'file', 'has no Repetier model id');
    }
    await _command(await _slug(file.printerId), 'copyModel', {
      'id': id,
      'autostart': true,
    });
  });

  @override
  Future<void> pause({String? printerId}) => guardRest(() async {
    await _command(await _slug(printerId), 'send', {'cmd': '@pause'});
  });

  @override
  Future<void> resume({String? printerId}) => guardRest(() async {
    await _command(await _slug(printerId), 'continueJob');
  });

  @override
  Future<void> cancel({String? printerId}) => guardRest(() async {
    await _command(await _slug(printerId), 'stopJob');
  });

  @override
  Future<RemoteFile> upload(
    String path,
    Uint8List bytes, {
    String? printerId,
    bool startPrint = false,
  }) => _upload(
    path,
    (name) => RestFile.bytes('filename', bytes, filename: name),
    printerId: printerId,
    startPrint: startPrint,
  );

  @override
  Future<RemoteFile> uploadStream(
    String path,
    Stream<List<int>> content, {
    required int length,
    String? printerId,
    bool startPrint = false,
    UploadProgress? onProgress,
    Future<void>? cancel,
  }) {
    final tracked = trackUploadProgress(content, length, onProgress);
    return _upload(
      path,
      (name) =>
          RestFile.stream('filename', tracked, length: length, filename: name),
      printerId: printerId,
      startPrint: startPrint,
      cancel: cancel,
    );
  }

  Future<RemoteFile> _upload(
    String path,
    RestFile Function(String name) restFile, {
    required String? printerId,
    required bool startPrint,
    Future<void>? cancel,
  }) => guardRest(() async {
    final slug = await _slug(printerId);
    final slash = path.lastIndexOf('/');
    final group = slash < 0 ? '' : path.substring(0, slash);
    final name = path.substring(slash + 1);
    final response = await _rest.upload(
      'printer/model/${Uri.encodeComponent(slug)}',
      query: {
        'a': 'upload',
        'name': name,
        if (group.isNotEmpty) 'group': group,
      },
      files: [restFile(name)],
      cancelToken: cancelTokenFor(cancel),
    );
    RepetierParsing.checkError(response.ensureSuccess().json);
    final model = (await _models(slug))
        .where((m) => m['name'] == name || m['name'] == _stem(name))
        .lastOrNull;
    if (model == null) {
      throw PrintServerException(
        PrintServerErrorKind.badResponse,
        message: 'Uploaded model $name not found',
      );
    }
    final file = RepetierParsing.model(model, slug);
    if (startPrint) await this.startPrint(file);
    return file;
  });

  static String _stem(String name) {
    final dot = name.lastIndexOf('.');
    return dot <= 0 ? name : name.substring(0, dot);
  }

  @override
  Future<void> sendGcode(String gcode, {String? printerId}) =>
      guardRest(() async {
        final slug = await _slug(printerId);
        for (final line in gcode.split('\n')) {
          if (line.trim().isEmpty) continue;
          await _command(slug, 'send', {'cmd': line.trim()});
        }
      });

  @override
  Future<void> setTemperature(
    String heater,
    double target, {
    String? printerId,
  }) {
    checkTargetTemperature(target);
    final (action, data) = RepetierParsing.temperatureCommand(
      heater,
      target.round(),
    );
    return guardRest(() async {
      await _command(await _slug(printerId), action, data);
    });
  }

  @override
  Future<void> setFanSpeed(double speed, {String? printerId}) {
    final pwm = fanSpeedToPwm(speed);
    return guardRest(() async {
      await _command(await _slug(printerId), 'setFanSpeed', {
        'speed': pwm,
        'fanId': 0,
      });
    });
  }

  @override
  Future<List<Webcam>> webcams({String? printerId}) => guardRest(() async {
    final config = await _action(await _slug(printerId), 'getPrinterConfig');
    return RepetierParsing.webcams(config, connection.baseUri);
  });

  @override
  Future<Uint8List> download(RemoteFile file) async =>
      throw const PrintServerException.unsupported(
        PrintServerCapability.download,
      );

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _rest.close();
  }
}
