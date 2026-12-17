import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    hide packageName, packageVersion;
import 'package:http/http.dart' as http;
import 'package:print3d_server_core/print3d_server_core.dart'
    hide packageName, packageVersion;
import 'package:print3d_server_prusaconnect/src/package_info.dart';
import 'package:print3d_server_prusaconnect/src/prusaconnect_parsing.dart';

/// Prusa Connect connector (the self-hosted server, API `/api/v1`).
///
/// Prusa Connect runs on the user's own hardware and serves every printer
/// that dialled in to it, so one client reaches several printers
/// ([PrintServerCapability.multiplePrinters]); printer ids are the device
/// ids the server minted.
///
/// Authentication: an API credential of the server, sent as
/// `Authorization: Bearer`. It is read from `credentials.token` (for
/// example from the app pairing flow) or `credentials.apiKey` (a pasted
/// credential). The `read` scope covers everything this client reads.
///
/// Files are those of the server's own storages (the file library a print
/// is started from), with [RemoteFile.path] `<storage>/<path>`. The job
/// history comes from `/api/v1/jobs`; the filament used and the time spent
/// printing are read from the stored `job.settled` events if the server
/// keeps a history.
///
/// [watch] follows the server's event stream (`/api/v1/events`, server-sent
/// events) and falls back to polling every [pollInterval] if the stream
/// fails. Control sends device commands (`pause_print`, `resume_print`,
/// `stop_print`, temperatures) and needs a credential with the `operate`
/// scope; raw G-code needs a grant an operator does not hold.
final class PrusaConnectClient implements PrintServerControl {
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
    bool liveEvents = true,
    Duration eventInterval = const Duration(seconds: 1),
  }) {
    final token = credentials.token ?? credentials.apiKey;
    return PrusaConnectClient._(
      connection,
      RestApiClient(
        baseUri: connection.baseUri,
        httpClient: httpClient,
        timeout: timeout,
        retry: retry,
        userAgent: '$packageName/$packageVersion',
        auth: connection.authKind == PrintServerAuthKind.none || token == null
            ? null
            : BearerAuth(token),
        defaultHeaders: const {'accept': 'application/json'},
      ),
      pollInterval,
      liveEvents,
      eventInterval,
    );
  }

  new _(
    this.connection,
    this._rest,
    this.pollInterval,
    this.liveEvents,
    this.eventInterval,
  );

  /// Port Prusa Connect listens on unless configured otherwise.
  static const defaultPort = 8080;

  /// mDNS service type the server announces itself with.
  static const mdnsServiceType = '_prusa-connect._tcp';

  /// Page size used when walking paged listings.
  static const _pageSize = 100;

  /// Folder depth [files] descends to at most.
  static const _maxDepth = 16;

  final RestApiClient _rest;

  /// Time between two status requests of [watch] while it polls.
  final Duration pollInterval;

  /// Whether [watch] follows the event stream (`true`) or polls.
  final bool liveEvents;

  /// Window the server coalesces events into (`interval_ms`, 0.1 to 10 s).
  final Duration eventInterval;

  /// Event types after which [watch] reads the whole device again.
  static const Set<String> _refetchEvents = {
    'com.prusa.connect.device.state.changed',
    'com.prusa.connect.device.presence.changed',
    'com.prusa.connect.device.arrived',
    'com.prusa.connect.device.departed',
    'com.prusa.connect.device.job.started',
    prusaConnectJobSettledEvent,
    'com.prusa.connect.stream.continuity.lost',
  };

  static const _telemetryEvent = 'com.prusa.connect.device.telemetry.sampled';

  var _closed = false;

  @override
  final ServerConnection connection;

  @override
  PrintServerType get type => PrintServerType.prusaConnect;

  @override
  Set<PrintServerCapability> get capabilities => const {
    PrintServerCapability.files,
    PrintServerCapability.fileMetadata,
    PrintServerCapability.thumbnails,
    PrintServerCapability.jobHistory,
    PrintServerCapability.status,
    PrintServerCapability.liveStatus,
    PrintServerCapability.download,
    PrintServerCapability.multiplePrinters,
    PrintServerCapability.control,
    PrintServerCapability.webcam,
  };

  Future<Map<String, dynamic>> _object(
    String path, [
    Map<String, Object?>? query,
  ]) async =>
      (await _rest.get(path, query: query)).ensureSuccess().json!
          as Map<String, dynamic>;

  static List<Map<String, dynamic>> _items(Map<String, dynamic> page) =>
      (page['items'] as List<dynamic>? ?? const [])
          .cast<Map<String, dynamic>>();

  static String? _cursor(Map<String, dynamic> page) => switch (page['cursor']) {
    final String c when c.isNotEmpty => c,
    _ => null,
  };

  @override
  Future<ServerInfo> testConnection() => guardRest(() async {
    // The principal needs a valid credential, the health check does not.
    final principal = await _object('api/v1/principal');
    final health = await _object('api/v1/health');
    final ui = await _object('api/v1/ui');
    return ServerInfo(
      type: type,
      name: (ui['title'] as String?) ?? connection.name,
      version: health['version'] as String?,
      authenticated: principal['principal'] != null,
    );
  });

  Future<List<Map<String, dynamic>>> _devices() async {
    final devices = <Map<String, dynamic>>[];
    for (var offset = 0; ; offset += _pageSize) {
      final page = await _object('api/v1/devices', {
        'sort': 'name',
        'limit': _pageSize,
        'offset': offset,
      });
      final items = _items(page);
      devices.addAll(items);
      final total = PrusaConnectParsing.toInt(page['total']);
      if (items.isEmpty ||
          items.length < _pageSize ||
          (total != null && devices.length >= total)) {
        return devices;
      }
    }
  }

  @override
  Future<List<RemotePrinter>> printers() => guardRest(
    () async => [
      for (final d in await _devices()) PrusaConnectParsing.printer(d),
    ],
  );

  Future<String> _deviceId(String? printerId) async {
    if (printerId != null) return printerId;
    final devices = await _devices();
    if (devices.isEmpty) {
      throw const PrintServerException(
        PrintServerErrorKind.notFound,
        message: 'No printer has dialled in to this Prusa Connect server',
      );
    }
    return devices.first['id'] as String;
  }

  @override
  Future<List<RemoteFile>> files({String? printerId}) => guardRest(() async {
    final storages = _items(await _object('api/v1/storages'));
    final result = <RemoteFile>[];
    for (final storage in storages) {
      if (storage['browse'] == false) continue;
      await _listFolder(storage['name'] as String, '', 0, result);
    }
    // The files are the server's; a printer id says where to print them.
    return [
      if (printerId == null)
        ...result
      else
        for (final f in result)
          RemoteFile(
            path: f.path,
            name: f.name,
            printerId: printerId,
            size: f.size,
            modified: f.modified,
            group: f.group,
            serverId: f.serverId,
          ),
    ];
  });

  Future<void> _listFolder(
    String storage,
    String path,
    int depth,
    List<RemoteFile> result,
  ) async {
    final listing = await _object(
      'api/v1/storages/${Uri.encodeComponent(storage)}/files',
      {if (path.isNotEmpty) 'path': path},
    );
    for (final entry in _items(listing)) {
      final entryPath = entry['path'] as String;
      if (PrusaConnectParsing.isFolder(entry)) {
        if (depth < _maxDepth) {
          await _listFolder(storage, entryPath, depth + 1, result);
        }
      } else if (PrusaConnectParsing.isPrintFile(entryPath)) {
        result.add(PrusaConnectParsing.file(storage, entry));
      }
    }
  }

  @override
  Future<SlicedFileMetadata?> fileMetadata(RemoteFile file) =>
      guardRest(() async {
        final (:storage, :path) = PrusaConnectParsing.storagePath(file);
        final base = 'api/v1/storages/${Uri.encodeComponent(storage)}';
        try {
          final entry = await _object('$base/stat', {'path': path});
          return PrusaConnectParsing.metadata(
            entry,
            thumbnailPath:
                '$base/thumbnail?path=${Uri.encodeQueryComponent(path)}',
          );
        } on RestNotFoundException {
          return null;
        }
      });

  @override
  Future<Uint8List> download(RemoteFile file) => guardRest(() async {
    final (:storage, :path) = PrusaConnectParsing.storagePath(file);
    final response = await _rest.download(
      'api/v1/storages/${Uri.encodeComponent(storage)}/content',
      query: {'path': path},
      headers: const {'accept': 'application/octet-stream'},
    );
    return response.ensureSuccess().bodyBytes;
  });

  /// Finished and running prints, newest start first.
  ///
  /// Without [printerId] the history covers every printer of the server.
  /// [since] keeps prints started at or after it.
  @override
  Future<Page<PrintJob>> jobHistory({
    String? printerId,
    DateTime? since,
    int limit = 50,
    String? cursor,
  }) {
    RangeError.checkValueInInterval(limit, 1, 1000, 'limit');
    return guardRest(() async {
      final page = await _object('api/v1/jobs', {
        'device_id': ?printerId,
        'limit': limit,
        'cursor': ?cursor,
      });
      final items = _items(page);
      final kept = [
        for (final job in items)
          if (since == null ||
              switch (DateTime.tryParse(job['started'] as String? ?? '')) {
                final started? => !started.isBefore(since),
                null => true,
              })
            job,
      ];
      final settled = await _settledJobs(kept);
      final jobs = [
        for (final job in kept)
          PrusaConnectParsing.job(job, settled: settled[job['id']]),
      ];
      // The rows are ordered by start, so an older one ends the history.
      final more = kept.length == items.length ? _cursor(page) : null;
      return Page(jobs, nextCursor: more);
    });
  }

  /// Reads the `job.settled` events of the ended prints in [jobs].
  ///
  /// A server that keeps no history (501), or a credential that may not
  /// read it, leaves the prints without filament and print time.
  Future<Map<String, PrusaConnectSettledJob>> _settledJobs(
    List<Map<String, dynamic>> jobs,
  ) async {
    final ended = [
      for (final job in jobs) ?DateTime.tryParse(job['ended'] as String? ?? ''),
    ];
    if (ended.isEmpty) return const {};
    ended.sort();
    final origins = {
      for (final job in jobs)
        if (job['ended'] != null) 'device:${job['device_id']}',
    };
    final facts = <Map<String, dynamic>>[];
    String? cursor;
    try {
      for (var pages = 0; pages < 20; pages++) {
        final page = await _object('api/v1/history/facts', {
          'types': prusaConnectJobSettledEvent,
          'origins': origins.join(','),
          'from': ended.first.toUtc().toIso8601String(),
          // `to` is exclusive.
          'to': ended.last
              .add(const Duration(milliseconds: 1))
              .toUtc()
              .toIso8601String(),
          'limit': _pageSize,
          'cursor': ?cursor,
        });
        final items = _items(page);
        facts.addAll(items);
        cursor = _cursor(page);
        if (cursor == null || items.isEmpty) break;
      }
    } on RestException catch (e) {
      if (e.statusCode case 403 || 404 || 501) return const {};
      rethrow;
    }
    return PrusaConnectParsing.settledJobs(facts);
  }

  Future<PrinterStatus> _status(String? printerId) async {
    final id = await _deviceId(printerId);
    final device = await _object('api/v1/devices/${Uri.encodeComponent(id)}');
    return PrusaConnectParsing.status(device);
  }

  @override
  Future<PrinterStatus> status({String? printerId}) =>
      guardRest(() => _status(printerId));

  /// Status updates of a printer.
  ///
  /// Reads the device, then follows its events: telemetry readings update
  /// the state tree, state, presence and job events read the device again.
  /// Without [liveEvents], or once the event stream fails (the error is
  /// passed on), the device is polled every [pollInterval].
  @override
  Stream<PrinterStatus> watch({String? printerId}) {
    var active = false;
    Timer? pollTimer;
    Timer? emitTimer;
    StreamSubscription<ServerSentEvent>? events;
    Map<String, dynamic>? device;
    late final StreamController<PrinterStatus> controller;

    void emit() {
      final current = device;
      if (!active || controller.isClosed || current == null) return;
      controller.add(PrusaConnectParsing.status(current));
    }

    void fail(Object error, StackTrace stackTrace) {
      if (!active || controller.isClosed) return;
      controller.addError(
        error is RestException ? error.toPrintServerException() : error,
        stackTrace,
      );
    }

    Future<String> deviceId() async => printerId ?? await _deviceId(null);

    Future<void> refetch() async {
      try {
        final id = await guardRest(deviceId);
        device = await guardRest(
          () => _object('api/v1/devices/${Uri.encodeComponent(id)}'),
        );
        emit();
      } on Object catch (error, stackTrace) {
        fail(error, stackTrace);
      }
    }

    Future<void> poll() async {
      if (!active || _closed) return;
      await refetch();
      if (active && !_closed) pollTimer = Timer(pollInterval, poll);
    }

    void startPolling() {
      unawaited(events?.cancel());
      events = null;
      pollTimer?.cancel();
      pollTimer = Timer(pollInterval, poll);
    }

    void onEvent(ServerSentEvent event) {
      if (event.event == _telemetryEvent) {
        final current = device;
        final data = switch (event.json) {
          {'data': final Map<String, dynamic> data} => data,
          _ => null,
        };
        if (current != null &&
            data != null &&
            PrusaConnectParsing.applyTelemetry(current, data)) {
          emitTimer ??= Timer(const Duration(milliseconds: 50), () {
            emitTimer = null;
            emit();
          });
        }
      } else if (_refetchEvents.contains(event.event)) {
        unawaited(refetch());
      }
    }

    Future<void> follow() async {
      await refetch();
      if (!active || _closed) return;
      final current = device;
      if (current == null) {
        startPolling();
        return;
      }
      events = _rest
          .events(
            'api/v1/events',
            query: {
              'origins': 'device:${current['id']}',
              'interval_ms': eventInterval.inMilliseconds.clamp(100, 10000),
            },
            headers: const {'accept': 'text/event-stream'},
            retryDelay: pollInterval,
            idleTimeout: const Duration(seconds: 90),
            // Missed telemetry is not replayed: read the device again.
            onReconnect: (_) => unawaited(refetch()),
          )
          .listen(
            (event) {
              try {
                onEvent(event);
              } on FormatException {
                // A frame that is no JSON envelope carries nothing for us.
              }
            },
            onError: (Object error, StackTrace stackTrace) {
              fail(error, stackTrace);
              if (active) startPolling();
            },
            onDone: () {
              if (active && events != null) startPolling();
            },
          );
    }

    controller = StreamController<PrinterStatus>(
      onListen: () {
        active = true;
        unawaited(liveEvents ? follow() : poll());
      },
      onCancel: () async {
        active = false;
        pollTimer?.cancel();
        emitTimer?.cancel();
        final subscription = events;
        events = null;
        await subscription?.cancel();
      },
    );
    return controller.stream;
  }

  Future<Map<String, dynamic>?> _command(
    String? printerId,
    String verb, [
    Map<String, Object> args = const {},
  ]) => guardRest(() async {
    final id = await _deviceId(printerId);
    final response = await _rest.post(
      'api/v1/devices/${Uri.encodeComponent(id)}/commands',
      body: RestBody.json({
        'verb': 'core.command.$verb',
        if (args.isNotEmpty)
          'args': {for (final e in args.entries) e.key: '${e.value}'},
      }),
    );
    final json = response.ensureSuccess().json;
    final result = json is Map<String, dynamic> ? json : null;
    if (result?['ok'] == false) {
      throw PrintServerException(
        PrintServerErrorKind.conflict,
        message:
            'The printer refused $verb: '
            '${result?['machine_reason'] ?? result?['answer'] ?? 'no reason'}',
      );
    }
    return result;
  });

  @override
  Future<void> pause({String? printerId}) => _command(printerId, 'pause_print');

  @override
  Future<void> resume({String? printerId}) =>
      _command(printerId, 'resume_print');

  @override
  Future<void> cancel({String? printerId}) => _command(printerId, 'stop_print');

  /// Prints [file] of a server storage on [RemoteFile.printerId] (or the
  /// first printer).
  ///
  /// The server sends the file to the printer's first storage (for example
  /// `usb/`) and starts it. A file of the same name on the printer is kept:
  /// the server sends the new one under a free name.
  @override
  Future<void> startPrint(RemoteFile file) => guardRest(() async {
    final (:storage, :path) = PrusaConnectParsing.storagePath(file);
    final id = await _deviceId(file.printerId);
    final device = 'api/v1/devices/${Uri.encodeComponent(id)}';
    final storages = _items(await _object('$device/storages'));
    final target = storages
        .where((s) => s['read_only'] != true)
        .map((s) => s['name'] as String?)
        .nonNulls
        .firstOrNull;
    if (target == null) {
      throw const PrintServerException(
        PrintServerErrorKind.conflict,
        message: 'The printer reports no writable storage',
      );
    }
    (await _rest.post(
      '$device/print',
      body: RestBody.json({
        'storage': storage,
        'source': path,
        'path': '$target/${file.name}',
        'keep_both': true,
      }),
      timeout: const Duration(minutes: 10),
    )).ensureSuccess();
  });

  @override
  Future<RemoteFile> upload(
    String path,
    Uint8List bytes, {
    String? printerId,
    bool startPrint = false,
  }) => _upload(
    path,
    () async => bytes,
    printerId: printerId,
    startPrint: startPrint,
  );

  /// Prusa Connect takes the file as the raw request body, which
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
      printerId: printerId,
      startPrint: startPrint,
      cancel: cancel,
    );
  }

  /// Uploads into the server storage named by the first segment of [path],
  /// or the first writable one. Existing files are replaced.
  Future<RemoteFile> _upload(
    String path,
    Future<Uint8List> Function() read, {
    required String? printerId,
    required bool startPrint,
    Future<void>? cancel,
  }) => guardRest(() async {
    final writable = [
      for (final s in _items(await _object('api/v1/storages')))
        if (s['write'] != false) s['name'] as String,
    ];
    if (writable.isEmpty) {
      throw const PrintServerException(
        PrintServerErrorKind.conflict,
        message: 'Prusa Connect has no writable storage',
      );
    }
    final segments = path.split('/').where((s) => s.isNotEmpty).toList();
    final storage = segments.length > 1 && writable.contains(segments.first)
        ? segments.removeAt(0)
        : writable.first;
    final relative = segments.join('/');
    final bytes = await read();
    final response = (await _rest.put(
      'api/v1/storages/${Uri.encodeComponent(storage)}/content',
      query: {'path': relative, 'replace': true},
      body: BytesBody(bytes),
      timeout: const Duration(minutes: 10),
      cancelToken: cancelTokenFor(cancel),
    )).ensureSuccess();
    final saved = response.json;
    final file = PrusaConnectParsing.file(storage, {
      'path': saved is Map<String, dynamic>
          ? saved['path'] as String? ?? relative
          : relative,
      'size': bytes.length,
    });
    final uploaded = RemoteFile(
      path: file.path,
      name: file.name,
      printerId: printerId,
      size: file.size,
      group: file.group,
      serverId: file.serverId,
    );
    if (startPrint) await this.startPrint(uploaded);
    return uploaded;
  });

  /// Runs [gcode] (one command per line) on the printer.
  ///
  /// Prusa Connect cannot check raw G-code, so it takes a grant above
  /// `operate`; a credential without it gets `forbidden`.
  @override
  Future<void> sendGcode(String gcode, {String? printerId}) =>
      guardRest(() async {
        final lines = [
          for (final line in const LineSplitter().convert(gcode))
            if (line.trim().isNotEmpty) line.trim(),
        ];
        if (lines.isEmpty) return;
        final id = await _deviceId(printerId);
        (await _rest.post(
          'api/v1/devices/${Uri.encodeComponent(id)}/gcode',
          body: RestBody.json({'lines': lines}),
        )).ensureSuccess();
      });

  /// Sets a target temperature: [heater] is `bed`, `chamber`, or `nozzle`
  /// (also `nozzle0`, `nozzle1`, ... as [status] names them; Prusa Connect
  /// sets the active tool).
  @override
  Future<void> setTemperature(
    String heater,
    double target, {
    String? printerId,
  }) {
    checkTargetTemperature(target);
    final value = target.round();
    final (verb, argument) = switch (heater) {
      'bed' => ('set_bed_temperature', 'bed_temperature'),
      'chamber' => ('set_chamber_target_temp', 'chamber.target_temp'),
      _ when RegExp(r'^nozzle\d*$').hasMatch(heater) => (
        'set_nozzle_temperature',
        'nozzle_temperature',
      ),
      _ => throw ArgumentError.value(heater, 'heater', 'is not known'),
    };
    return _command(printerId, verb, {argument: value});
  }

  /// Prusa Connect offers no command for the print fan.
  @override
  Future<void> setFanSpeed(double speed, {String? printerId}) async =>
      throw const PrintServerException(
        PrintServerErrorKind.unsupported,
        message: 'Prusa Connect has no print fan command',
      );

  /// Cameras watching the printer.
  ///
  /// [Webcam.snapshotUri] (`/api/v1/cameras/{name}/snapshot`) and
  /// [Webcam.streamUri] (`/stream`, multipart MJPEG) need the same
  /// credential: load a still image with [snapshot].
  @override
  Future<List<Webcam>> webcams({String? printerId}) => guardRest(() async {
    final id = await _deviceId(printerId);
    final cameras = _items(await _object('api/v1/cameras', {'device': id}));
    return [
      for (final camera in cameras)
        if (camera['name'] case final String name)
          Webcam(
            id: name,
            name: name,
            snapshotUri: camera['snapshot'] == false
                ? null
                : _rest.resolve(
                    'api/v1/cameras/${Uri.encodeComponent(name)}/snapshot',
                  ),
            streamUri: camera['stream'] == true
                ? _rest.resolve(
                    'api/v1/cameras/${Uri.encodeComponent(name)}/stream',
                  )
                : null,
            service: camera['stream'] == true
                ? WebcamService.mjpegStreamer
                : WebcamService.unknown,
            targetFps: switch (PrusaConnectParsing.toInt(
              camera['min_interval_ms'],
            )) {
              final int ms when ms > 0 => (1000 / ms).floor(),
              _ => null,
            },
          ),
    ];
  });

  /// The latest still image of [webcam], or `null` if the camera has none
  /// yet.
  Future<Uint8List?> snapshot(Webcam webcam) => guardRest(() async {
    final uri = webcam.snapshotUri;
    if (uri == null) return null;
    final response = (await _rest.download(
      uri.toString(),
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
