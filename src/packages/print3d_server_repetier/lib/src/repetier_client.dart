import 'dart:convert';
import 'dart:typed_data';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    hide packageName, packageVersion;
import 'package:http/http.dart' as http;
import 'package:print3d_server_core/print3d_server_core.dart'
    hide packageName, packageVersion;
import 'package:print3d_server_repetier/src/package_info.dart';
import 'package:print3d_server_repetier/src/repetier_control.dart';
import 'package:print3d_server_repetier/src/repetier_extras.dart';
import 'package:print3d_server_repetier/src/repetier_files.dart';
import 'package:print3d_server_repetier/src/repetier_history.dart';
import 'package:print3d_server_repetier/src/repetier_parsing.dart';
import 'package:print3d_server_repetier/src/repetier_queue.dart';

/// Repetier-Server connector.
///
/// Authenticates with `credentials.apiKey` in the `x-api-key` header (the
/// documented alternative to the `apikey` query parameter, which proxies
/// may log). Models (files) are stored per printer; pass a printer slug as
/// `printerId`. The job history comes from `historyList`; [history],
/// [historySummary], [historyReport] and [deleteHistoryEntry] give the
/// Repetier-specific parts.
///
/// Printer control ([PrintServerControl]) uses the printer API actions
/// (`copyModel`, `stopJob`, `continueJob`, `send`, temperatures, fans) and
/// the model upload; heaters are `extruder0`, ..., `bed`, `bed1`, ...,
/// `chamber`, `chamber1`, ... as reported in the status.
///
/// File management beyond the interface: [thumbnails] and [thumbnailBytes]
/// for the server-rendered images, [deleteFile], model groups
/// ([modelGroups], [createModelGroup], [deleteModelGroup], [moveToGroup])
/// and [freeSpace].
///
/// Manual control: [emergencyStop], [home], [move], [selectExtruder],
/// [setSpeedFactor], [setFlowFactor], [setFan] and the extended
/// [printerState].
///
/// Job queue and messages: [jobQueue], [startQueuedJob], [removeQueuedJob],
/// [messages] and [dismissMessage].
///
/// Repetier-only extras: [externalCommands], [runExternalCommand],
/// [webCalls], [executeWebCall], [gpioPins], [script], [runScript],
/// [setShutdownAfterPrint], [consoleLog] and [quickCommands].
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
    PrintServerCapability.download,
    PrintServerCapability.jobHistory,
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

  /// Jobs of the history, newest first, paged by an offset cursor.
  ///
  /// Without [printerId] the jobs of all printers are listed. Paging stops
  /// at the first job that started before [since].
  @override
  Future<Page<PrintJob>> jobHistory({
    String? printerId,
    DateTime? since,
    int limit = 50,
    String? cursor,
  }) {
    RangeError.checkValueInInterval(limit, 1, 1000, 'limit');
    final start = cursor == null ? 0 : int.tryParse(cursor);
    if (start == null || start < 0) {
      throw ArgumentError.value(cursor, 'cursor', 'is not a history offset');
    }
    return guardRest(() async {
      final entries = await _historyPage(printerId, start, limit);
      final jobs = [for (final e in entries) e.job];
      final kept = since == null
          ? jobs
          : [
              for (final job in jobs)
                if (job.startedAt == null || !job.startedAt!.isBefore(since))
                  job,
            ];
      final more = entries.length == limit && kept.length == jobs.length;
      return Page(kept, nextCursor: more ? '${start + limit}' : null);
    });
  }

  /// Entries of the history with all Repetier fields, newest first,
  /// [limit] entries from the offset [start]. Without [printerId] the jobs
  /// of all printers are listed.
  Future<List<RepetierHistoryEntry>> history({
    String? printerId,
    int start = 0,
    int limit = 50,
  }) {
    RangeError.checkNotNegative(start, 'start');
    RangeError.checkValueInInterval(limit, 1, 1000, 'limit');
    return guardRest(() => _historyPage(printerId, start, limit));
  }

  Future<List<RepetierHistoryEntry>> _historyPage(
    String? printerId,
    int start,
    int limit,
  ) async {
    final slug = await _slug(printerId);
    final json = await _command(slug, 'historyList', {
      'allPrinter': printerId == null,
      'limit': limit,
      'page': 0,
      'slug': slug,
      'start': start,
      'uuid': '',
    });
    final list = (json! as Map<String, dynamic>)['list'] as List<dynamic>?;
    final entries = [
      for (final e in (list ?? const []).cast<Map<String, dynamic>>())
        RepetierParsing.historyEntry(e),
    ];
    return entries..sort((a, b) {
      final aStart = a.job.startedAt;
      final bStart = b.job.startedAt;
      if (aStart == null || bStart == null) return 0;
      return bStart.compareTo(aStart);
    });
  }

  /// Monthly statistics of [year] (`historySummary`); without [printerId]
  /// for all printers.
  Future<List<RepetierHistorySummary>> historySummary(
    int year, {
    String? printerId,
  }) => guardRest(() async {
    final slug = await _slug(printerId);
    final json = await _command(slug, 'historySummary', {
      'allPrinter': printerId == null,
      'slug': slug,
      'year': year,
    });
    final list = (json! as Map<String, dynamic>)['list'] as List<dynamic>?;
    return [
      for (final e in (list ?? const []).cast<Map<String, dynamic>>())
        RepetierParsing.historySummary(e),
    ];
  });

  /// Deletes the history entry [id] (`historyDeleteEntry`).
  Future<void> deleteHistoryEntry(String id, {String? printerId}) {
    final value =
        int.tryParse(id) ??
        (throw ArgumentError.value(id, 'id', 'is not a history id'));
    return guardRest(() async {
      RepetierParsing.checkOk(
        await _command(await _slug(printerId), 'historyDeleteEntry', {
          'id': value,
        }),
      );
    });
  }

  /// The PDF report of the history entry [id]
  /// (`printer/export/<slug>?a=history_report`), loaded with the API key
  /// header. Only entries with [RepetierHistoryEntry.hasReport] have one.
  Future<Uint8List> historyReport(String id, {String? printerId}) {
    final value =
        int.tryParse(id) ??
        (throw ArgumentError.value(id, 'id', 'is not a history id'));
    return guardRest(() async {
      final slug = await _slug(printerId);
      final response = await _rest.download(
        'printer/export/${Uri.encodeComponent(slug)}',
        query: {'a': 'history_report', 'id': '$value'},
      );
      return response.ensureSuccess().bodyBytes;
    });
  }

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

  /// The Repetier model id of [file], or an [ArgumentError].
  static int _modelId(RemoteFile file) =>
      int.tryParse(file.serverId ?? '') ??
      (throw ArgumentError.value(file, 'file', 'has no Repetier model id'));

  @override
  Future<void> startPrint(RemoteFile file) => guardRest(() async {
    await _command(await _slug(file.printerId), 'copyModel', {
      'id': _modelId(file),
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

  /// Longest wait for an upload. The connection's timeout covers a whole
  /// request, which is too short for a large file on a slow network; use
  /// `cancel` to stop earlier.
  static const _uploadTimeout = Duration(minutes: 30);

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
      timeout: _uploadTimeout,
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
  Future<void> setFanSpeed(double speed, {String? printerId}) =>
      setFan(0, speed, printerId: printerId);

  /// Sets the fan [fanId] (index in [RepetierPrinterState.fans]) to
  /// [speed] from 0 to 1 (`setFanSpeed`).
  Future<void> setFan(int fanId, double speed, {String? printerId}) {
    RangeError.checkNotNegative(fanId, 'fanId');
    final pwm = fanSpeedToPwm(speed);
    return guardRest(() async {
      await _command(await _slug(printerId), 'setFanSpeed', {
        'speed': pwm,
        'fanId': fanId,
      });
    });
  }

  /// Extended state of the printer [printerId] (`stateList`): position,
  /// homed axes, factors, fans, layer and more.
  Future<RepetierPrinterState> printerState({String? printerId}) =>
      guardRest(() async {
        final slug = await _slug(printerId);
        final states = (await _action(slug, 'stateList'))! as Map;
        final state = states[slug];
        if (state is! Map<String, dynamic>) {
          throw PrintServerException(
            PrintServerErrorKind.notFound,
            message: 'No state for printer $slug',
          );
        }
        return RepetierParsing.printerState(state);
      });

  /// Stops the printer at once (`emergencyStop`). The printer usually needs
  /// a reset or reconnect afterwards.
  Future<void> emergencyStop({String? printerId}) => guardRest(() async {
    await _command(await _slug(printerId), 'emergencyStop');
  });

  /// Homes [axes] (all axes if empty) with `G28`.
  Future<void> home({Set<RepetierAxis> axes = const {}, String? printerId}) {
    final names = [
      for (final axis in RepetierAxis.values)
        if (axes.contains(axis)) '${axis.name.toUpperCase()}0',
    ];
    return sendGcode(['G28', ...names].join(' '), printerId: printerId);
  }

  /// Moves the toolhead (`move`): by [x], [y], [z] mm and extrudes [e] mm
  /// if [relative] (the default), otherwise to these positions. Axes that
  /// are `null` stay where they are. [speed] is in mm/s; the server clamps
  /// the target to the printer's configured build volume.
  Future<void> move({
    double? x,
    double? y,
    double? z,
    double? e,
    double speed = 100,
    bool relative = true,
    String? printerId,
  }) {
    if (!(speed > 0) || !speed.isFinite) {
      throw ArgumentError.value(speed, 'speed', 'must be positive');
    }
    for (final (name, value) in [('x', x), ('y', y), ('z', z), ('e', e)]) {
      if (value != null && !value.isFinite) {
        throw ArgumentError.value(value, name, 'must be finite');
      }
    }
    if (x == null && y == null && z == null && e == null) {
      throw ArgumentError('Nothing to move');
    }
    return guardRest(() async {
      await _command(await _slug(printerId), 'move', {
        'speed': speed,
        'relative': relative,
        'x': ?x,
        'y': ?y,
        'z': ?z,
        'e': ?e,
      });
    });
  }

  /// Makes the extruder [index] (from 0) the active one (`T<index>`).
  Future<void> selectExtruder(int index, {String? printerId}) {
    RangeError.checkNotNegative(index, 'index');
    return sendGcode('T$index', printerId: printerId);
  }

  /// Sets the speed factor to [percent] (100 is normal speed,
  /// `setSpeedMultiply`).
  Future<void> setSpeedFactor(int percent, {String? printerId}) =>
      _factor('setSpeedMultiply', percent, printerId);

  /// Sets the flow factor to [percent] (100 is normal flow,
  /// `setFlowMultiply`).
  Future<void> setFlowFactor(int percent, {String? printerId}) =>
      _factor('setFlowMultiply', percent, printerId);

  Future<void> _factor(String action, int percent, String? printerId) {
    RangeError.checkValueInInterval(percent, 1, 1000, 'percent');
    return guardRest(() async {
      await _command(await _slug(printerId), action, {'speed': percent});
    });
  }

  /// Webcams for [printerId] (`getPrinterConfig`).
  ///
  /// Repetier camera URLs include the API key as a query parameter. Treat
  /// the returned URIs as credentials: do not log or share them.
  @override
  Future<List<Webcam>> webcams({String? printerId}) => guardRest(() async {
    final slug = await _slug(printerId);
    final config = await _action(slug, 'getPrinterConfig');
    return RepetierParsing.webcams(
      config,
      connection.baseUri,
      slug,
      apiKey: _apiKey,
    );
  });

  /// Commands configured for [printerId] in the server's web interface
  /// (`quickCommands` and `buttonCommands` of `getPrinterConfig`). Buttons
  /// without G-code are left out. Run one with [sendGcode].
  Future<List<RepetierQuickCommand>> quickCommands({String? printerId}) =>
      guardRest(() async {
        final slug = await _slug(printerId);
        return RepetierParsing.quickCommands(
          await _action(slug, 'getPrinterConfig'),
        );
      });

  /// Downloads the G-code of [file] (`printer/model/<slug>?a=download`).
  @override
  Future<Uint8List> download(RemoteFile file) {
    final id = _modelId(file);
    return guardRest(() async {
      final slug = await _slug(file.printerId);
      final response = await _rest.download(
        'printer/model/${Uri.encodeComponent(slug)}',
        query: {'a': 'download', 'id': '$id'},
      );
      return response.ensureSuccess().bodyBytes;
    });
  }

  /// Server-rendered images of [file] (`dyn/render_image`), smallest first.
  ///
  /// The paths need authentication; load them with [thumbnailBytes].
  Future<List<Thumbnail>> thumbnails(RemoteFile file) {
    final id = _modelId(file);
    return guardRest(() async {
      final slug = await _slug(file.printerId);
      return [
        for (final size in RepetierImageSize.values)
          RepetierParsing.renderImage('$id', slug, size),
      ];
    });
  }

  /// Image bytes of [thumbnail] from [fileMetadata] or [thumbnails],
  /// downloaded with this client's authentication (the API key header), so
  /// the app never builds image URLs that contain the key.
  ///
  /// Throws an [ArgumentError] for paths outside `dyn/render_image`.
  Future<Uint8List> thumbnailBytes(Thumbnail thumbnail) {
    final bytes = thumbnail.bytes;
    if (bytes != null) return Future.syncValue(bytes);
    final path = thumbnail.path;
    final uri = path == null ? null : Uri.tryParse(path);
    if (uri == null ||
        uri.hasScheme ||
        uri.hasAuthority ||
        uri.path != RepetierParsing.renderImagePath) {
      throw ArgumentError.value(path, 'thumbnail', 'is not a render image');
    }
    return guardRest(() async {
      final response = await _rest.download(
        RepetierParsing.renderImagePath,
        query: uri.queryParameters,
      );
      return response.ensureSuccess().bodyBytes;
    });
  }

  /// Deletes the model [file] (`removeModel`).
  Future<void> deleteFile(RemoteFile file) {
    final id = _modelId(file);
    return guardRest(() async {
      final json = await _command(await _slug(file.printerId), 'removeModel', {
        'id': id,
      });
      RepetierParsing.checkOk(json);
    });
  }

  /// Names of the model groups of the printer [printerId]
  /// (`listModelGroups`); `#` is the default group.
  Future<List<String>> modelGroups({String? printerId}) => guardRest(
    () async => RepetierParsing.groupNames(
      await _command(await _slug(printerId), 'listModelGroups'),
    ),
  );

  /// Creates the model group [name] (`addModelGroup`).
  Future<void> createModelGroup(String name, {String? printerId}) =>
      _groupCommand('addModelGroup', {'groupName': name}, printerId);

  /// Deletes the model group [name] (`delModelGroup`); its models move to
  /// the default group.
  Future<void> deleteModelGroup(String name, {String? printerId}) =>
      _groupCommand('delModelGroup', {'groupName': name}, printerId);

  /// Moves the model [file] into the group [group]
  /// (`moveModelFileToGroup`); `#` is the default group.
  Future<void> moveToGroup(RemoteFile file, String group) {
    final id = _modelId(file);
    return _groupCommand('moveModelFileToGroup', {
      'groupName': group,
      'id': id,
    }, file.printerId);
  }

  Future<void> _groupCommand(
    String action,
    Map<String, Object?> data,
    String? printerId,
  ) => guardRest(() async {
    RepetierParsing.checkOk(
      await _command(await _slug(printerId), action, data),
    );
  });

  /// The job queue of the printer [printerId] (`listJobs`), including the
  /// job that is printing.
  Future<List<RepetierQueuedJob>> jobQueue({String? printerId}) =>
      guardRest(() async {
        final slug = await _slug(printerId);
        final json = await _command(slug, 'listJobs');
        return [
          for (final j in RepetierParsing.list(json))
            RepetierParsing.queuedJob(j, slug),
        ];
      });

  /// Starts the queued job [id] (`startJob`).
  Future<void> startQueuedJob(String id, {String? printerId}) =>
      _jobCommand('startJob', id, printerId);

  /// Removes the job [id] from the queue (`removeJob`).
  Future<void> removeQueuedJob(String id, {String? printerId}) =>
      _jobCommand('removeJob', id, printerId);

  Future<void> _jobCommand(String action, String id, String? printerId) {
    final value =
        int.tryParse(id) ??
        (throw ArgumentError.value(id, 'id', 'is not a job id'));
    return guardRest(() async {
      RepetierParsing.checkOk(
        await _command(await _slug(printerId), action, {'id': value}),
      );
    });
  }

  /// Messages of the server and its printers (`messages`).
  Future<List<RepetierMessage>> messages({String? printerId}) => guardRest(
    () async {
      final json = await _command(await _slug(printerId), 'messages');
      return [
        for (final m in RepetierParsing.list(json)) RepetierParsing.message(m),
      ];
    },
  );

  /// Removes [message] (`removeMessage`). With [unpause] a printer that
  /// waits for the message continues.
  Future<void> dismissMessage(
    RepetierMessage message, {
    bool unpause = false,
  }) => guardRest(() async {
    RepetierParsing.checkOk(
      await _command(await _slug(message.printerId), 'removeMessage', {
        'id': message.id,
        'a': unpause ? 'unpause' : '',
      }),
    );
  });

  /// Commands the server runs on its host (`listExternalCommands`).
  Future<List<RepetierExternalCommand>> externalCommands({String? printerId}) =>
      guardRest(() async {
        final json = await _command(
          await _slug(printerId),
          'listExternalCommands',
        );
        return [
          for (final c in RepetierParsing.list(json))
            RepetierParsing.externalCommand(c),
        ];
      });

  /// Runs the external command [id] (`runExternalCommand`). Ask the user
  /// [RepetierExternalCommand.confirm] first.
  Future<void> runExternalCommand(int id, {String? printerId}) {
    RangeError.checkNotNegative(id, 'id');
    return guardRest(() async {
      RepetierParsing.checkOk(
        await _command(await _slug(printerId), 'runExternalCommand', {
          'id': id,
        }),
      );
    });
  }

  /// Web calls configured on the server (`webCallsList`).
  Future<List<RepetierWebCall>> webCalls({String? printerId}) =>
      guardRest(() async {
        final json = await _command(await _slug(printerId), 'webCallsList');
        final list = (json! as Map<String, dynamic>)['list'] as List<dynamic>?;
        return [
          for (final c in (list ?? const []).cast<Map<String, dynamic>>())
            RepetierParsing.webCall(c),
        ];
      });

  /// Runs the web call [name] (`webCallExecute`) with the answers [params]
  /// to its question.
  Future<void> executeWebCall(
    String name, {
    List<String> params = const [],
    String? printerId,
  }) {
    if (name.isEmpty) throw ArgumentError.value(name, 'name', 'is empty');
    return guardRest(() async {
      RepetierParsing.checkOk(
        await _command(await _slug(printerId), 'webCallExecute', {
          'name': name,
          'params': params,
        }),
      );
    });
  }

  /// GPIO pins configured on the server (`GPIOGetList`), read-only.
  Future<List<RepetierGpioPin>> gpioPins({String? printerId}) =>
      guardRest(() async {
        final json = await _command(await _slug(printerId), 'GPIOGetList');
        final list = (json! as Map<String, dynamic>)['list'] as List<dynamic>?;
        return [
          for (final p in (list ?? const []).cast<Map<String, dynamic>>())
            RepetierParsing.gpioPin(p),
        ];
      });

  /// The printer script [name] (`getScript`), for example `start`, `end`,
  /// `kill` or `pause`.
  Future<RepetierScript> script(String name, {String? printerId}) {
    if (name.isEmpty) throw ArgumentError.value(name, 'name', 'is empty');
    return guardRest(() async {
      final json =
          (await _command(await _slug(printerId), 'getScript', {'name': name}))!
              as Map<String, dynamic>;
      return RepetierScript(
        name: json['name'] as String? ?? name,
        content: json['script'] as String? ?? '',
      );
    });
  }

  /// Runs the printer script [name] (`runScript`).
  Future<void> runScript(String name, {String? printerId}) {
    if (name.isEmpty) throw ArgumentError.value(name, 'name', 'is empty');
    return guardRest(() async {
      RepetierParsing.checkOk(
        await _command(await _slug(printerId), 'runScript', {'script': name}),
      );
    });
  }

  /// Whether the server shuts the printer down after the current print
  /// (`setShutdownAfterPrint`).
  Future<void> setShutdownAfterPrint(bool shutdown, {String? printerId}) =>
      guardRest(() async {
        RepetierParsing.checkOk(
          await _command(await _slug(printerId), 'setShutdownAfterPrint', {
            // Sent as a string, like the C# reference client does.
            'shutdown': '$shutdown',
          }),
        );
      });

  /// Lines of the printer communication after the id [start] (`response`).
  ///
  /// [filter] is the server's bit mask of line types: 1 sent commands, 2
  /// acknowledgements and temperatures, 4 other answers and messages, 8
  /// received lines. Repetier-Server 2.0 requires it, so it is always sent;
  /// the default asks for all of them. Poll with the returned
  /// [RepetierConsoleLog.lastId]. It is 0 if no line matches the filter.
  Future<RepetierConsoleLog> consoleLog({
    int start = 0,
    int filter = 15,
    String? printerId,
  }) {
    RangeError.checkNotNegative(start, 'start');
    return guardRest(() async {
      final json = await _command(await _slug(printerId), 'response', {
        'start': start,
        'filter': filter,
      });
      return RepetierParsing.consoleLog(json, start: start);
    });
  }

  /// Storage space of the server (`freeSpace`).
  Future<RepetierDiskSpace> freeSpace({String? printerId}) => guardRest(
    () async => RepetierParsing.diskSpace(
      await _command(await _slug(printerId), 'freeSpace'),
    ),
  );

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _rest.close();
  }
}
