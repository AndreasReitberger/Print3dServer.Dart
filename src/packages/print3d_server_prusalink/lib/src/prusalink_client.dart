import 'dart:async';
import 'dart:typed_data';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    hide packageName, packageVersion;
import 'package:http/http.dart' as http;
import 'package:print3d_server_core/print3d_server_core.dart'
    hide packageName, packageVersion;
import 'package:print3d_server_prusalink/src/package_info.dart';
import 'package:print3d_server_prusalink/src/prusalink_parsing.dart';

/// PrusaLink connector (Original Prusa printers with Buddy firmware).
///
/// Authentication follows [ServerConnection.authKind]:
/// - `login` (usual): HTTP Digest with `connection.username` (default
///   `maker`) and `credentials.password`, both shown on the printer under
///   Settings > Network > PrusaLink,
/// - `apiKey`: `credentials.apiKey` in `X-Api-Key` (older firmware),
/// - `none`: no authentication.
///
/// PrusaLink serves one printer ([prusaLinkPrinterId]), keeps no job
/// history and has no WebSocket: [watch] polls `/api/v1/status` every
/// [pollInterval]. Control covers start, pause, resume, cancel, upload and
/// cameras; G-code, temperature and fan calls throw `unsupported`.
final class PrusaLinkClient implements PrintServerControl {
  /// Creates a client for [connection].
  ///
  /// [httpClient], [timeout] and [retry] are for tests and special setups.
  factory(
    ServerConnection connection,
    PrintServerCredentials credentials, {
    http.Client? httpClient,
    Duration timeout = const Duration(seconds: 15),
    RetryPolicy? retry,
    Duration pollInterval = const Duration(seconds: 2),
  }) {
    final apiKey = credentials.apiKey;
    final password = credentials.password;
    final auth = switch (connection.authKind) {
      PrintServerAuthKind.login when password != null => DigestAuth(
        connection.username ?? defaultUsername,
        password,
      ),
      PrintServerAuthKind.apiKey when apiKey != null => ApiKeyAuth.header(
        apiKey,
        name: 'X-Api-Key',
      ),
      _ => null,
    };
    return PrusaLinkClient._(
      connection,
      RestApiClient(
        baseUri: connection.baseUri,
        httpClient: httpClient,
        timeout: timeout,
        retry: retry,
        userAgent: '$packageName/$packageVersion',
        auth: auth,
        defaultHeaders: const {'accept': 'application/json'},
      ),
      pollInterval,
    );
  }

  new _(this.connection, this._rest, this.pollInterval);

  /// User name PrusaLink uses unless it was changed on the printer.
  static const defaultUsername = 'maker';

  final RestApiClient _rest;

  /// Time between two status requests of [watch].
  final Duration pollInterval;

  var _closed = false;

  @override
  final ServerConnection connection;

  @override
  PrintServerType get type => PrintServerType.prusaLink;

  @override
  Set<PrintServerCapability> get capabilities => const {
    PrintServerCapability.files,
    PrintServerCapability.fileMetadata,
    PrintServerCapability.thumbnails,
    PrintServerCapability.status,
    PrintServerCapability.liveStatus,
    PrintServerCapability.download,
    PrintServerCapability.control,
    PrintServerCapability.webcam,
  };

  Future<Map<String, dynamic>> _object(String path) async =>
      (await _rest.get(path)).ensureSuccess().json! as Map<String, dynamic>;

  /// The response JSON, or `null` for `204 No Content`.
  Future<Map<String, dynamic>?> _optionalObject(String path) async {
    final response = (await _rest.get(path)).ensureSuccess();
    if (response.statusCode == 204 || response.bodyBytes.isEmpty) return null;
    return response.json! as Map<String, dynamic>;
  }

  static String _encodePath(String path) => path
      .split('/')
      .where((s) => s.isNotEmpty)
      .map(Uri.encodeComponent)
      .join('/');

  @override
  Future<ServerInfo> testConnection() => guardRest(() async {
    final version = await _object('api/version');
    final info = await _object('api/v1/info');
    return ServerInfo(
      type: type,
      name:
          (info['name'] ?? info['hostname'] ?? version['hostname']) as String?,
      version: (version['server'] ?? version['version']) as String?,
      apiVersion: version['api'] as String?,
    );
  });

  @override
  Future<List<RemotePrinter>> printers() => guardRest(() async {
    final info = await _object('api/v1/info');
    final status = await _object('api/v1/status');
    final printer = status['printer'] as Map<String, dynamic>;
    final name = info['name'] as String?;
    return [
      RemotePrinter(
        id: prusaLinkPrinterId,
        name: name == null || name.isEmpty ? connection.name : name,
        state: PrusaLinkParsing.printerState(printer['state'] as String?),
      ),
    ];
  });

  @override
  Future<List<RemoteFile>> files({String? printerId}) => guardRest(() async {
    final storages = PrusaLinkParsing.storages(await _object('api/v1/storage'));
    final result = <RemoteFile>[];
    for (final storage in storages) {
      await _listFolder(storage, null, result);
    }
    return result;
  });

  Future<void> _listFolder(
    String folder,
    String? group,
    List<RemoteFile> result,
  ) async {
    final listing = await _object('api/v1/files/${_encodePath(folder)}/');
    final children = listing['children'] as List<dynamic>? ?? const [];
    for (final child in children.cast<Map<String, dynamic>>()) {
      final name = child['name'] as String;
      if (PrusaLinkParsing.isFolder(child)) {
        final display = (child['display_name'] ?? name) as String;
        await _listFolder(
          '$folder/$name',
          group == null ? display : '$group/$display',
          result,
        );
      } else if (PrusaLinkParsing.isPrintFile(child)) {
        if (PrusaLinkParsing.file(child, folder, group: group)
            case final file?) {
          result.add(file);
        }
      }
    }
  }

  Future<Map<String, dynamic>> _fileDetail(RemoteFile file) =>
      _object('api/v1/files/${_encodePath(file.path)}');

  @override
  Future<SlicedFileMetadata?> fileMetadata(RemoteFile file) =>
      guardRest(() async {
        try {
          return PrusaLinkParsing.metadata(await _fileDetail(file));
        } on RestNotFoundException {
          return null;
        }
      });

  @override
  Future<Uint8List> download(RemoteFile file) => guardRest(() async {
    var path = file.serverId;
    if (path == null) {
      final refs = (await _fileDetail(file))['refs'] as Map<String, dynamic>?;
      path = refs?['download'] as String?;
    }
    if (path == null) {
      throw const PrintServerException(
        PrintServerErrorKind.notFound,
        message: 'PrusaLink offers no download for this file',
      );
    }
    final response = await _rest.download(
      path,
      headers: const {'accept': 'application/octet-stream'},
    );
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

  Future<PrinterStatus> _status() async {
    final status = await _object('api/v1/status');
    final job = status['job'] == null
        ? null
        : await _optionalObject('api/v1/job');
    return PrusaLinkParsing.status(status, job);
  }

  @override
  Future<PrinterStatus> status({String? printerId}) => guardRest(_status);

  @override
  Stream<PrinterStatus> watch({String? printerId}) {
    Timer? timer;
    var active = false;
    late final StreamController<PrinterStatus> controller;

    Future<void> poll() async {
      if (!active || _closed) return;
      try {
        final status = await guardRest(_status);
        if (active && !controller.isClosed) controller.add(status);
      } on Object catch (error, stackTrace) {
        if (active && !controller.isClosed) {
          controller.addError(error, stackTrace);
        }
      }
      if (active && !_closed) timer = Timer(pollInterval, poll);
    }

    controller = StreamController<PrinterStatus>(
      onListen: () {
        active = true;
        unawaited(poll());
      },
      onCancel: () {
        active = false;
        timer?.cancel();
      },
    );
    return controller.stream;
  }

  /// Id of the running job; throws `conflict` if nothing is printing.
  Future<int> _jobId() async {
    final status = await _object('api/v1/status');
    final job = status['job'] as Map<String, dynamic>?;
    final id = PrusaLinkParsing.toInt(job?['id']);
    if (id == null) {
      throw const PrintServerException(
        PrintServerErrorKind.conflict,
        message: 'No print job is running',
      );
    }
    return id;
  }

  @override
  Future<void> startPrint(RemoteFile file) => guardRest(() async {
    (await _rest.post('api/v1/files/${_encodePath(file.path)}'))
        .ensureSuccess();
  });

  @override
  Future<void> pause({String? printerId}) => guardRest(() async {
    (await _rest.put('api/v1/job/${await _jobId()}/pause')).ensureSuccess();
  });

  @override
  Future<void> resume({String? printerId}) => guardRest(() async {
    (await _rest.put('api/v1/job/${await _jobId()}/resume')).ensureSuccess();
  });

  @override
  Future<void> cancel({String? printerId}) => guardRest(() async {
    (await _rest.delete('api/v1/job/${await _jobId()}')).ensureSuccess();
  });

  /// Uploads to the first writable storage (USB before internal), or to
  /// the storage named by the first segment of [path] if it exists.
  ///
  /// Existing files are overwritten.
  @override
  Future<RemoteFile> upload(
    String path,
    Uint8List bytes, {
    String? printerId,
    bool startPrint = false,
  }) => _upload(path, () async => bytes, startPrint: startPrint);

  /// PrusaLink takes the file as the raw request body, which
  /// `ar_rest_api_client` sends from memory: [content] is read into memory
  /// first ([onProgress] reports reading it).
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
      () => readUploadContent(tracked, length),
      startPrint: startPrint,
      cancel: cancel,
    );
  }

  /// Longest wait for an upload. The connection's timeout covers a whole
  /// request, which is too short for a large file on a slow network; use
  /// `cancel` to stop earlier.
  static const _uploadTimeout = Duration(minutes: 30);

  Future<RemoteFile> _upload(
    String path,
    Future<Uint8List> Function() read, {
    required bool startPrint,
    Future<void>? cancel,
  }) => guardRest(() async {
    // Also lets Digest auth learn the nonce before the body is sent.
    final writable = PrusaLinkParsing.writableStorages(
      await _object('api/v1/storage'),
    );
    if (writable.isEmpty) {
      throw const PrintServerException(
        PrintServerErrorKind.conflict,
        message: 'PrusaLink has no writable storage',
      );
    }
    final segments = path.split('/').where((s) => s.isNotEmpty).toList();
    final storage = segments.length > 1 && writable.contains(segments.first)
        ? segments.removeAt(0)
        : writable.first;
    final target = '$storage/${segments.join('/')}';
    final bytes = await read();
    (await _rest.put(
      'api/v1/files/${_encodePath(target)}',
      body: BytesBody(bytes),
      headers: {
        'print-after-upload': startPrint ? '?1' : '?0',
        'overwrite': '?1',
      },
      timeout: _uploadTimeout,
      cancelToken: cancelTokenFor(cancel),
    )).ensureSuccess();
    final name = segments.last;
    return RemoteFile(
      path: target,
      name: name,
      printerId: prusaLinkPrinterId,
      size: bytes.length,
      group: segments.length > 1
          ? segments.sublist(0, segments.length - 1).join('/')
          : null,
    );
  });

  @override
  Future<void> sendGcode(String gcode, {String? printerId}) async =>
      throw _noEndpoint('G-code');

  @override
  Future<void> setTemperature(
    String heater,
    double target, {
    String? printerId,
  }) async => throw _noEndpoint('temperature');

  @override
  Future<void> setFanSpeed(double speed, {String? printerId}) async =>
      throw _noEndpoint('fan');

  static PrintServerException _noEndpoint(String what) => PrintServerException(
    PrintServerErrorKind.unsupported,
    message: 'PrusaLink has no $what endpoint',
  );

  /// Cameras connected to PrusaLink.
  ///
  /// [Webcam.snapshotUri] points to `/api/v1/cameras/{id}/snap`, which
  /// needs the same authentication: load it with [snapshot].
  @override
  Future<List<Webcam>> webcams({String? printerId}) => guardRest(() async {
    final response = (await _rest.get('api/v1/cameras')).ensureSuccess();
    final json = response.json;
    // Older firmware answers {"camera_list": [...]}.
    final list = json is Map<String, dynamic>
        ? json['camera_list'] as List<dynamic>
        : json! as List<dynamic>;
    return [
      for (final camera in PrusaLinkParsing.cameras(list))
        Webcam(
          name: camera.name,
          snapshotUri: _rest.resolve(
            'api/v1/cameras/${Uri.encodeComponent(camera.id)}/snap',
          ),
        ),
    ];
  });

  /// The latest image (PNG or JPEG) of a camera, or of the default camera
  /// if [webcam] is `null`; `null` if no image is available yet.
  Future<Uint8List?> snapshot([Webcam? webcam]) => guardRest(() async {
    final uri = webcam?.snapshotUri;
    final response = (await _rest.download(
      uri?.toString() ?? 'api/v1/cameras/snap',
      headers: const {'accept': 'image/*'},
    )).ensureSuccess();
    if (response.statusCode == 204 || response.bodyBytes.isEmpty) return null;
    return response.bodyBytes;
  });

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _rest.close();
  }
}
