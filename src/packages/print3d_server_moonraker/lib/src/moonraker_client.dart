import 'dart:async';
import 'dart:typed_data';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    hide packageName, packageVersion;
import 'package:http/http.dart' as http;
import 'package:print3d_server_core/print3d_server_core.dart'
    hide packageName, packageVersion;
import 'package:print3d_server_moonraker/src/klipper_control.dart';
import 'package:print3d_server_moonraker/src/klipper_objects.dart';
import 'package:print3d_server_moonraker/src/klippy_state.dart';
import 'package:print3d_server_moonraker/src/moonraker_files.dart';
import 'package:print3d_server_moonraker/src/moonraker_history.dart';
import 'package:print3d_server_moonraker/src/moonraker_integrations.dart';
import 'package:print3d_server_moonraker/src/moonraker_job_queue.dart';
import 'package:print3d_server_moonraker/src/moonraker_machine.dart';
import 'package:print3d_server_moonraker/src/moonraker_parsing.dart';
import 'package:print3d_server_moonraker/src/moonraker_power.dart';
import 'package:print3d_server_moonraker/src/moonraker_session.dart';
import 'package:print3d_server_moonraker/src/moonraker_updates.dart';
import 'package:print3d_server_moonraker/src/moonraker_webcams.dart';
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
  /// [liveCheckInterval] is how long the live status may stay silent
  /// before the server is asked whether it is still there,
  /// [klippyCheckInterval] how often it is asked for Klipper's state while
  /// Klipper is not connected or still starting.
  factory(
    ServerConnection connection,
    PrintServerCredentials credentials, {
    http.Client? httpClient,
    Duration timeout = const Duration(seconds: 15),
    RetryPolicy? retry,
    void Function(AuthTokens? tokens)? onTokensChanged,
    RestWebSocketConnector? webSocketConnector,
    Duration liveCheckInterval = const Duration(seconds: 5),
    Duration klippyCheckInterval = const Duration(seconds: 2),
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
          liveCheckInterval,
          klippyCheckInterval,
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
          liveCheckInterval,
          klippyCheckInterval,
          session: session,
        );
      case _:
        return MoonrakerClient._(
          connection,
          build(null),
          webSocketConnector,
          liveCheckInterval,
          klippyCheckInterval,
        );
    }
  }

  new _(
    this.connection,
    this._rest,
    this._connector,
    this._liveCheckInterval,
    this._klippyCheckInterval, {
    this._session,
    this._apiKey,
  });

  /// Objects that `status` and `watch` read besides the temperatures.
  static const _jobObjects = ['webhooks', 'print_stats', 'display_status'];

  /// Temperature objects used until Klipper's objects are known.
  static const _defaultTemperatures = ['heater_bed', 'extruder'];

  /// Objects for `status` and `watch` with the given temperature objects.
  static Map<String, List<String>?> _statusSubscription(
    List<String> temperatures,
  ) => {
    for (final o in [..._jobObjects, ...temperatures]) o: null,
  };

  /// Klipper's objects, cached after the first successful listing.
  KlipperObjects? _objects;

  final RestApiClient _rest;
  final RestApiClient? _session;
  final RestWebSocketConnector? _connector;
  final Duration _liveCheckInterval;
  final Duration _klippyCheckInterval;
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

  /// Klippy's state and message (`server/info`, then `printer/info` while
  /// Moonraker is connected to Klippy).
  Future<KlippyStatus> klippyStatus() => guardRest(() async {
    final server = await _result<Map<String, dynamic>>('server/info');
    final state = KlippyState.fromName(server['klippy_state']);
    if (server['klippy_connected'] != true ||
        state == KlippyState.disconnected) {
      return const KlippyStatus(state: KlippyState.disconnected);
    }
    try {
      final printer = await _result<Map<String, dynamic>>('printer/info');
      final message = printer['state_message'] as String?;
      return KlippyStatus(
        state: KlippyState.fromName(printer['state'] ?? server['klippy_state']),
        message: message == null || message.isEmpty ? null : message,
      );
    } on RestServerException catch (e) {
      if (e.statusCode == 503) return KlippyStatus(state: state);
      rethrow;
    }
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

  /// Content of the folder [path] of the `gcodes` root (empty for the
  /// root), without walking sub folders.
  Future<MoonrakerDirectory> directory([String path = '']) =>
      guardRest(() async {
        final folder = gcodesPath(path, allowRoot: true);
        final result = await _result<Map<String, dynamic>>(
          'server/files/directory',
          {'path': folder.isEmpty ? 'gcodes' : 'gcodes/$folder'},
        );
        return MoonrakerDirectory.fromJson(result, folder);
      });

  /// Creates the folder [path] (relative to the `gcodes` root).
  Future<void> createDirectory(String path) {
    final folder = gcodesPath(path);
    return guardRest(
      () => _post('server/files/directory', {'path': 'gcodes/$folder'}),
    );
  }

  /// Deletes the folder [path] (relative to the `gcodes` root). Without
  /// [force] Moonraker refuses folders that are not empty.
  Future<void> deleteDirectory(String path, {bool force = false}) {
    final folder = gcodesPath(path);
    return guardRest(() async {
      (await _rest.delete(
        'server/files/directory',
        query: {'path': 'gcodes/$folder', 'force': '$force'},
      )).ensureSuccess();
    });
  }

  /// Deletes [file] from the `gcodes` root.
  Future<void> deleteFile(RemoteFile file) {
    final path = gcodesPath(file.path);
    return guardRest(() async {
      (await _rest.delete('server/files/gcodes/${_encodePath(path)}'))
          .ensureSuccess();
    });
  }

  /// Moves or renames the file or folder [source] to [destination] (both
  /// relative to the `gcodes` root). Moonraker refuses to move the file
  /// that is being printed.
  Future<void> move(String source, String destination) {
    final from = gcodesPath(source);
    final to = gcodesPath(destination);
    return guardRest(
      () => _post('server/files/move', {
        'source': 'gcodes/$from',
        'dest': 'gcodes/$to',
      }),
    );
  }

  /// Copies the file or folder [source] to [destination] (both relative to
  /// the `gcodes` root).
  Future<void> copy(String source, String destination) {
    final from = gcodesPath(source);
    final to = gcodesPath(destination);
    return guardRest(
      () => _post('server/files/copy', {
        'source': 'gcodes/$from',
        'dest': 'gcodes/$to',
      }),
    );
  }

  /// Scans the metadata of [file] again (`server/files/metascan`), for
  /// example after it was uploaded by another tool.
  Future<SlicedFileMetadata> metascan(RemoteFile file) {
    final path = gcodesPath(file.path);
    return guardRest(() async {
      final response = await _rest.post(
        'server/files/metascan',
        query: {'filename': path},
      );
      return MoonrakerParsing.metadata(
        MoonrakerParsing.result<Map<String, dynamic>>(
          response.ensureSuccess().json,
        ),
        path,
      );
    });
  }

  /// Thumbnails of [file] (`server/files/thumbnails`), smallest first.
  Future<List<Thumbnail>> thumbnails(RemoteFile file) {
    final path = gcodesPath(file.path);
    return guardRest(() async {
      final result = await _result<List<dynamic>>('server/files/thumbnails', {
        'filename': path,
      });
      return [
        for (final t in result.cast<Map<String, dynamic>>())
          Thumbnail(
            width: (t['width'] as num).toInt(),
            height: (t['height'] as num).toInt(),
            path: 'server/files/gcodes/${t['thumbnail_path']}',
          ),
      ]..sort((a, b) => (a.width * a.height).compareTo(b.width * b.height));
    });
  }

  /// Image bytes of [thumbnail] from [fileMetadata] or [thumbnails],
  /// downloaded with this client's authentication.
  ///
  /// Throws an [ArgumentError] for thumbnails outside the `gcodes` root.
  Future<Uint8List> thumbnailBytes(Thumbnail thumbnail) {
    final bytes = thumbnail.bytes;
    if (bytes != null) return Future.syncValue(bytes);
    const prefix = 'server/files/gcodes/';
    final path = thumbnail.path;
    if (path == null || !path.startsWith(prefix)) {
      throw ArgumentError.value(path, 'thumbnail', 'is not a gcodes file');
    }
    final relative = gcodesPath(path.substring(prefix.length));
    return guardRest(() async {
      final response = await _rest.download('$prefix${_encodePath(relative)}');
      return response.ensureSuccess().bodyBytes;
    });
  }

  static String _encodePath(String path) =>
      path.split('/').map(Uri.encodeComponent).join('/');

  /// Totals of the job history (jobs, times, filament).
  Future<MoonrakerHistoryTotals> historyTotals() => guardRest(() async {
    final result = await _result<Map<String, dynamic>>('server/history/totals');
    return MoonrakerHistoryTotals.fromJson(
      result['job_totals'] as Map<String, dynamic>,
    );
  });

  /// Sets the totals of the job history to zero and returns the totals
  /// before the reset. Jobs stay in the history.
  Future<MoonrakerHistoryTotals> resetHistoryTotals() => guardRest(() async {
    final response = await _rest.post('server/history/reset_totals');
    final result = MoonrakerParsing.result<Map<String, dynamic>>(
      response.ensureSuccess().json,
    );
    return MoonrakerHistoryTotals.fromJson(
      result['last_totals'] as Map<String, dynamic>,
    );
  });

  /// The history job with the id [id] ([PrintJob.id]).
  Future<PrintJob> job(String id) => guardRest(() async {
    final result = await _result<Map<String, dynamic>>('server/history/job', {
      'uid': id,
    });
    return MoonrakerParsing.job(result['job'] as Map<String, dynamic>);
  });

  /// Removes the job [id] from the history and returns the ids of the
  /// removed jobs. The printed file is kept.
  Future<List<String>> deleteJob(String id) => _deleteJobs({'uid': id});

  /// Removes all jobs from the history and returns their ids. The totals
  /// are kept, see [resetHistoryTotals].
  Future<List<String>> clearHistory() => _deleteJobs({'all': 'true'});

  Future<List<String>> _deleteJobs(Map<String, Object?> query) =>
      guardRest(() async {
        final response = await _rest.delete('server/history/job', query: query);
        final result = MoonrakerParsing.result<Map<String, dynamic>>(
          response.ensureSuccess().json,
        );
        return [
          for (final id in result['deleted_jobs'] as List<dynamic>? ?? const [])
            '$id',
        ];
      });

  /// Jobs added to or finished in the history (`notify_history_changed`)
  /// on [session].
  Stream<MoonrakerHistoryEvent> historyChanges(MoonrakerSession session) =>
      session.notifications
          .where((n) => n.method == 'notify_history_changed')
          .expand<MoonrakerHistoryEvent>(
            (n) => switch (n.params) {
              [
                {'job': final Map<String, dynamic> job, 'action': final action},
                ...,
              ] =>
                [
                  MoonrakerHistoryEvent(switch (action) {
                    'added' => MoonrakerHistoryAction.added,
                    'finished' => MoonrakerHistoryAction.finished,
                    _ => MoonrakerHistoryAction.unknown,
                  }, MoonrakerParsing.job(job)),
                ],
              _ => const [],
            },
          );

  /// The printer objects Klipper offers (`printer/objects/list`): heaters,
  /// sensors, fans, macros and more.
  ///
  /// Throws a [PrintServerException] with status code 503 while Klipper is
  /// not connected. The result is also used by [status] from then on.
  Future<KlipperObjects> printerObjects() => guardRest(() async {
    final result = await _result<Map<String, dynamic>>('printer/objects/list');
    return _objects = KlipperObjects(
      (result['objects'] as List<dynamic>).cast<String>(),
    );
  });

  /// Target ranges of all heaters and temperature fans from Klipper's
  /// configuration (`configfile.settings`), keyed by object name such as
  /// `extruder` or `heater_generic chamber`.
  ///
  /// Throws a [PrintServerException] with status code 503 while Klipper is
  /// not connected.
  Future<Map<String, KlipperHeaterLimits>> heaterLimits() =>
      guardRest(() async {
        final result = await _result<Map<String, dynamic>>(
          'printer/objects/query',
          {'configfile': 'settings'},
        );
        final status = result['status'];
        final configfile = status is Map<String, dynamic>
            ? status['configfile']
            : null;
        return KlipperHeaterLimits.fromSettings(
          configfile is Map<String, dynamic> ? configfile['settings'] : null,
        );
      });

  /// Typed state of all objects of [KlipperObjects.subscription]
  /// (temperatures, fans, toolhead, job, Klippy state).
  ///
  /// Throws a [PrintServerException] with status code 503 while Klipper is
  /// not connected.
  Future<KlipperStatus> klipperStatus() async {
    final objects = await printerObjects();
    return await guardRest(() async {
      final result = await _result<Map<String, dynamic>>(
        'printer/objects/query',
        {for (final o in objects.subscription().keys) o: ''},
      );
      final status = <String, Map<String, dynamic>>{};
      MoonrakerParsing.mergeStatus(status, result['status']);
      return KlipperStatus.fromObjects(status);
    });
  }

  /// Reads all heaters and temperature sensors Klipper offers; the object
  /// list is read once.
  @override
  Future<PrinterStatus> status({String? printerId}) => guardRest(() async {
    var objects = _objects;
    if (objects == null) {
      try {
        objects = await printerObjects();
      } on PrintServerException catch (e) {
        if (e.statusCode != 503) rethrow;
      }
    }
    final status = await _query([
      ..._jobObjects,
      ...?objects?.temperatureObjects,
      if (objects == null) ..._defaultTemperatures,
    ]);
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
  /// Lists Klipper's objects, subscribes to the job objects and all
  /// heaters and temperature sensors, and merges `notify_status_update`
  /// changes. While Klipper is not connected the stream reports
  /// `offline`; the objects are listed again when it becomes ready. After
  /// a reconnect the status is read again.
  ///
  /// A lost connection is reported as `unreachable` error; the stream goes
  /// on with a fresh status once the session is connected again. When the
  /// server disappears without closing the connection (power cut, network
  /// gone), the stream reports the same error and ends.
  @override
  Stream<PrinterStatus> watch({String? printerId}) => _watchObjects(
    subscription: (objects) => _statusSubscription(
      objects?.temperatureObjects ?? _defaultTemperatures,
    ),
    map: (status) => status.klippyReady
        ? MoonrakerParsing.status(status.objects)
        : PrinterStatus(
            printerId: moonrakerPrinterId,
            state: status.klippyState.isFailure
                ? PrinterState.error
                : PrinterState.offline,
            message: status.klippyMessage,
          ),
  );

  /// Live Klipper state over a [session] that is open while the stream is
  /// listened to: like [watch], but subscribes to all objects of
  /// [KlipperObjects.subscription] (toolhead with position and homed axes,
  /// speed and flow factor, all heaters, sensors, fans and filament
  /// sensors) and reports them as [KlipperStatus].
  ///
  /// While Klipper is not ready, only [KlipperStatus.klippyState] and
  /// [KlipperStatus.klippyMessage] are set.
  Stream<KlipperStatus> watchKlipper() => _watchObjects(
    subscription: (objects) =>
        objects?.subscription() ??
        {
          for (final o in [
            ...KlipperObjects.statusObjects,
            ..._defaultTemperatures,
          ])
            o: null,
        },
    map: (status) => status.klippyReady
        ? KlipperStatus.fromObjects(status.objects)
        : KlipperStatus.fromObjects({
            'webhooks': {
              'state': status.klippyState.name,
              'state_message': ?status.klippyMessage,
            },
          }),
  );

  /// Opens a session while the stream is listened to, lists Klipper's
  /// objects, subscribes to [subscription] of them (`null` while Klipper
  /// is not ready) and maps every merged status with [map]. Subscribes
  /// again when Klipper becomes ready, or stops with an error after a
  /// restart.
  Stream<T> _watchObjects<T>({
    required Map<String, List<String>?> Function(KlipperObjects? objects)
    subscription,
    required T Function(MoonrakerStatus status) map,
  }) {
    late final StreamController<T> controller;
    MoonrakerSession? current;
    Timer? liveCheck;
    Timer? klippyCheck;
    var heard = true;
    var checking = false;
    var checkingKlippy = false;
    var listings = 0;

    void fail(Object error, [StackTrace? stackTrace]) {
      if (!controller.isClosed) controller.addError(error, stackTrace);
    }

    Future<void> subscribe(MoonrakerSession session) async {
      final listing = ++listings;
      KlipperObjects? objects;
      try {
        final result = await session.call('printer.objects.list');
        objects = _objects = KlipperObjects(
          ((result! as Map<String, dynamic>)['objects'] as List<dynamic>)
              .cast<String>(),
        );
      } on PrintServerException catch (e) {
        if (e.kind == PrintServerErrorKind.unreachable ||
            e.kind == PrintServerErrorKind.timeout) {
          rethrow;
        }
        // Klipper not ready: listed again when it is.
      }
      // Klipper has fewer objects before it is ready: an older list must
      // not replace the subscription of a newer one.
      if (listing != listings) return;
      await session.subscribe(subscription(objects));
    }

    // Moonraker announces a restarted Klipper only when it is ready, not
    // when it stops with an error. So the server is asked until Klipper has
    // finished starting, one way or the other.
    Future<void> checkKlippy(MoonrakerSession session) async {
      if (checkingKlippy || !session.isReady) return;
      checkingKlippy = true;
      try {
        final info = await session.call('server.info');
        if (klippyCheck != null &&
            info is Map<String, dynamic> &&
            info['klippy_connected'] == true &&
            _isSettled(KlippyState.fromName(info['klippy_state']))) {
          await subscribe(session);
        }
      } on PrintServerException {
        // Asked again; a lost connection is reported by its state.
      } finally {
        checkingKlippy = false;
      }
    }

    // A connection that broke without being closed looks open forever, so a
    // silent server is asked for a sign of life.
    Future<void> check(MoonrakerSession session) async {
      if (checking || !session.isReady) return;
      if (heard) {
        heard = false;
        return;
      }
      checking = true;
      try {
        await session.call('server.info').timeout(_liveCheckInterval * 2);
      } on TimeoutException {
        if (heard || !session.isReady || controller.isClosed) return;
        liveCheck?.cancel();
        fail(_lostError());
        unawaited(controller.close());
        await session.close();
      } on PrintServerException {
        // Any answer will do; a lost connection is reported by its state.
      } finally {
        checking = false;
      }
    }

    Future<void> start() async {
      final session = current = this.session();
      session.states.listen((state) {
        if (state == MoonrakerSessionState.reconnecting) fail(_lostError());
      });
      liveCheck = Timer.periodic(
        _liveCheckInterval,
        (_) => unawaited(check(session)),
      );
      session.notifications.listen((notification) {
        heard = true;
        if (notification.method == 'notify_klippy_ready' && session.isReady) {
          unawaited(subscribe(session).then((_) {}, onError: (_) {}));
        }
      });
      session.status.listen(
        (status) {
          if (controller.isClosed) return;
          if (_isSettled(status.klippyState)) {
            klippyCheck?.cancel();
            klippyCheck = null;
          } else {
            klippyCheck ??= Timer.periodic(
              _klippyCheckInterval,
              (_) => unawaited(checkKlippy(session)),
            );
          }
          controller.add(map(status));
        },
        onError: fail,
        onDone: () {
          liveCheck?.cancel();
          klippyCheck?.cancel();
          klippyCheck = null;
          if (!controller.isClosed) unawaited(controller.close());
        },
      );
      try {
        await session.connect();
        await subscribe(session);
      } on PrintServerException catch (error, stackTrace) {
        if (session.state == MoonrakerSessionState.closed) {
          fail(error, stackTrace);
          if (!controller.isClosed) await controller.close();
        }
        // Otherwise the session reconnects and subscribes again.
      }
    }

    controller = StreamController<T>(
      onListen: () => unawaited(start()),
      onCancel: () async {
        liveCheck?.cancel();
        klippyCheck?.cancel();
        klippyCheck = null;
        await current?.close();
      },
    );
    return controller.stream;
  }

  /// Whether Klipper has finished starting, successfully or not.
  static bool _isSettled(KlippyState state) => switch (state) {
    KlippyState.ready || KlippyState.shutdown || KlippyState.error => true,
    KlippyState.disconnected ||
    KlippyState.startup ||
    KlippyState.unknown => false,
  };

  static PrintServerException _lostError() => const PrintServerException(
    PrintServerErrorKind.unreachable,
    message: 'Moonraker connection lost',
  );

  Future<void> _post(
    String path, [
    Map<String, Object?>? body,
    Duration? timeout,
  ]) async {
    (await _rest.post(
      path,
      body: body == null ? null : RestBody.json(body),
      timeout: timeout,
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
  }) => _upload(
    path,
    bytes.length,
    (name) => RestFile.bytes('file', bytes, filename: name),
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
      length,
      (name) =>
          RestFile.stream('file', tracked, length: length, filename: name),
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
    int length,
    RestFile Function(String name) file, {
    required bool startPrint,
    Future<void>? cancel,
  }) => guardRest(() async {
    final slash = path.lastIndexOf('/');
    final folder = slash < 0 ? '' : path.substring(0, slash);
    final name = path.substring(slash + 1);
    final response = await _rest.upload(
      'server/files/upload',
      files: [file(name)],
      fields: {
        'root': 'gcodes',
        if (folder.isNotEmpty) 'path': folder,
        if (startPrint) 'print': 'true',
      },
      timeout: _uploadTimeout,
      cancelToken: cancelTokenFor(cancel),
    );
    final json = response.ensureSuccess().json! as Map<String, dynamic>;
    final item = (json['result'] ?? json) as Map<String, dynamic>;
    final stored =
        (item['item'] as Map<String, dynamic>?)?['path'] as String? ?? path;
    return RemoteFile(
      path: stored,
      name: stored.split('/').last,
      size: length,
      group: folder.isEmpty ? null : folder,
    );
  });

  /// Longest wait for a script. Moonraker answers only after Klipper has
  /// finished it, and homing can take longer than the connection's timeout.
  static const _scriptTimeout = Duration(minutes: 1);

  /// Runs [gcode] and completes when Klipper has finished it, or with a
  /// [PrintServerException] of kind `timeout` after one minute; the script
  /// then keeps running.
  @override
  Future<void> sendGcode(String gcode, {String? printerId}) => guardRest(
    () => _post('printer/gcode/script', {'script': gcode}, _scriptTimeout),
  );

  @override
  Future<void> setTemperature(
    String heater,
    double target, {
    String? printerId,
  }) {
    checkTargetTemperature(target);
    final name = MoonrakerParsing.heaterName(heater);
    switch (KlipperObjects.typeOf(heater.trim())) {
      case 'temperature_fan':
        return sendGcode(
          'SET_TEMPERATURE_FAN_TARGET TEMPERATURE_FAN=$name '
          'TARGET=${target.toStringAsFixed(1)}',
        );
      case 'temperature_sensor':
        throw ArgumentError.value(heater, 'heater', 'has no target');
    }
    return sendGcode(
      'SET_HEATER_TEMPERATURE HEATER=$name '
      'TARGET=${target.toStringAsFixed(1)}',
    );
  }

  @override
  Future<void> setFanSpeed(double speed, {String? printerId}) =>
      sendGcode('M106 S${fanSpeedToPwm(speed)}');

  /// Temperature presets stored by Mainsail and Fluidd in Moonraker's
  /// database; empty if neither frontend stored any.
  Future<List<MoonrakerTemperaturePreset>> temperaturePresets() async {
    final mainsail = await _databaseItem('mainsail', 'presets');
    final fluidd = await _databaseItem(
      'fluidd',
      'uiSettings.dashboard.tempPresets',
    );
    final mainsailPresets = mainsail is Map<String, dynamic>
        ? mainsail['presets']
        : null;
    return [
      if (mainsailPresets is Map<String, dynamic>)
        for (final MapEntry(:key, :value) in mainsailPresets.entries)
          if (value is Map<String, dynamic>)
            MoonrakerTemperaturePreset.fromJson(
              value,
              MoonrakerPresetSource.mainsail,
              id: key,
            ),
      if (fluidd is List)
        for (final value in fluidd.whereType<Map<String, dynamic>>())
          MoonrakerTemperaturePreset.fromJson(
            value,
            MoonrakerPresetSource.fluidd,
          ),
    ];
  }

  /// The value of [key] in [namespace], or `null` if it does not exist.
  Future<Object?> _databaseItem(String namespace, String key) async {
    try {
      final result = await guardRest(
        () => _result<Map<String, dynamic>>('server/database/item', {
          'namespace': namespace,
          'key': key,
        }),
      );
      return result['value'];
    } on PrintServerException catch (e) {
      if (e.kind == PrintServerErrorKind.notFound) return null;
      rethrow;
    }
  }

  /// Sets the target temperatures of [preset] and then runs its G-code,
  /// like the frontends do.
  Future<void> runPreset(MoonrakerTemperaturePreset preset) async {
    for (final MapEntry(:key, :value) in preset.targets.entries) {
      await setTemperature(key, value);
    }
    final gcode = preset.gcode;
    if (gcode != null) await sendGcode(gcode);
  }

  /// State of the Spoolman integration. Fails with kind `notFound` if
  /// `[spoolman]` is not configured.
  Future<MoonrakerSpoolmanStatus> spoolmanStatus() => guardRest(() async {
    final result = await _result<Map<String, dynamic>>(
      'server/spoolman/status',
    );
    return MoonrakerSpoolmanStatus.fromJson(result);
  });

  /// Tracks filament usage on the spool [spoolId], or stops tracking with
  /// `null`. Returns the active spool id.
  Future<int?> setActiveSpool(int? spoolId) => guardRest(() async {
    final response = await _rest.post(
      'server/spoolman/spool_id',
      body: RestBody.json({'spool_id': spoolId}),
    );
    final result = MoonrakerParsing.result<Map<String, dynamic>>(
      response.ensureSuccess().json,
    );
    return (result['spool_id'] as num?)?.toInt();
  });

  /// The spool [id] from Spoolman (through Moonraker's proxy).
  Future<MoonrakerSpool> spool(int id) async {
    final json = await _spoolman('GET', '/v1/spool/$id');
    return MoonrakerSpool.fromJson(json! as Map<String, dynamic>);
  }

  /// The spools of Spoolman, without archived ones unless [archived].
  Future<List<MoonrakerSpool>> spools({bool archived = false}) async {
    final json = await _spoolman(
      'GET',
      '/v1/spool',
      query: 'allow_archived=$archived',
    );
    return [
      for (final spool
          in (json as List<dynamic>? ?? const [])
              .whereType<Map<String, dynamic>>())
        MoonrakerSpool.fromJson(spool),
    ];
  }

  Future<Object?> _spoolman(String method, String path, {String? query}) =>
      guardRest(() async {
        final response = await _rest.post(
          'server/spoolman/proxy',
          body: RestBody.json({
            'use_v2_response': true,
            'request_method': method,
            'path': path,
            'query': ?query,
          }),
        );
        final result = MoonrakerParsing.result<Map<String, dynamic>>(
          response.ensureSuccess().json,
        );
        final error = result['error'];
        if (error is Map<String, dynamic>) {
          final status = (error['status_code'] as num?)?.toInt();
          throw PrintServerException(
            switch (status) {
              404 => PrintServerErrorKind.notFound,
              401 => PrintServerErrorKind.unauthorized,
              403 => PrintServerErrorKind.forbidden,
              _ => PrintServerErrorKind.server,
            },
            message: 'Spoolman $method $path: ${error['message']}',
            statusCode: status,
          );
        }
        return result['response'];
      });

  /// Announcements of Moonraker, without dismissed ones unless
  /// [includeDismissed].
  Future<List<MoonrakerAnnouncement>> announcements({
    bool includeDismissed = false,
  }) => guardRest(() async {
    final result = await _result<Map<String, dynamic>>(
      'server/announcements/list',
      {'include_dismissed': '$includeDismissed'},
    );
    return _announcements(result);
  });

  static List<MoonrakerAnnouncement> _announcements(
    Map<String, dynamic> json,
  ) => [
    for (final entry
        in (json['entries'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>())
      MoonrakerAnnouncement.fromJson(entry),
  ];

  /// Dismisses the announcement [id]; with [wakeAfter] it shows again
  /// after that time.
  Future<void> dismissAnnouncement(String id, {Duration? wakeAfter}) =>
      guardRest(
        () => _post('server/announcements/dismiss', {
          'entry_id': id,
          'wake_time': ?wakeAfter?.inSeconds,
        }),
      );

  /// The active spool id whenever it changes (`notify_active_spool_set`)
  /// on [session].
  Stream<int?> activeSpoolChanges(MoonrakerSession session) => _notifications(
    session,
    'notify_active_spool_set',
  ).map((json) => (json['spool_id'] as num?)?.toInt());

  /// Whether Moonraker is connected to Spoolman, on each change
  /// (`notify_spoolman_status_changed`) on [session].
  Stream<bool> spoolmanConnectionChanges(MoonrakerSession session) =>
      _notifications(
        session,
        'notify_spoolman_status_changed',
      ).map((json) => json['spoolman_connected'] == true);

  /// The current announcements after each update
  /// (`notify_announcement_update`) on [session].
  Stream<List<MoonrakerAnnouncement>> announcementUpdates(
    MoonrakerSession session,
  ) =>
      _notifications(session, 'notify_announcement_update').map(_announcements);

  /// Hardware, operating system and services of the Moonraker host.
  Future<MoonrakerSystemInfo> systemInfo() => guardRest(() async {
    final result = await _result<Map<String, dynamic>>('machine/system_info');
    return MoonrakerSystemInfo.fromJson(
      result['system_info'] as Map<String, dynamic>? ?? const {},
    );
  });

  /// Current load of the Moonraker host.
  Future<MoonrakerProcStats> procStats() => guardRest(() async {
    final result = await _result<Map<String, dynamic>>('machine/proc_stats');
    return MoonrakerProcStats.fromJson(result);
  });

  /// Restarts the system service [service], one of
  /// [MoonrakerSystemInfo.services] (for example `klipper`, `crowsnest`).
  /// Restarting `moonraker` closes all connections for a while.
  Future<void> restartService(String service) {
    if (service.trim().isEmpty) {
      throw ArgumentError.value(service, 'service', 'must not be empty');
    }
    return guardRest(
      () => _post('machine/services/restart', {'service': service.trim()}),
    );
  }

  /// Recent temperatures, targets, powers and fan speeds per sensor
  /// (Klipper object name), for charts. With [includeMonitors] sensors
  /// that may miss readings are included.
  Future<Map<String, MoonrakerTemperatureHistory>> temperatureStore({
    bool includeMonitors = false,
  }) => guardRest(() async {
    final result = await _result<Map<String, dynamic>>(
      'server/temperature_store',
      {'include_monitors': '$includeMonitors'},
    );
    return {
      for (final MapEntry(:key, :value) in result.entries)
        if (value is Map<String, dynamic>)
          key: MoonrakerTemperatureHistory.fromJson(value),
    };
  });

  /// Installed software and available updates, as last checked by
  /// Moonraker.
  Future<MoonrakerUpdateStatus> updateStatus() => guardRest(() async {
    final result = await _result<Map<String, dynamic>>('machine/update/status');
    return MoonrakerUpdateStatus.fromJson(result);
  });

  /// Lets Moonraker check for updates of [name], or of all software, and
  /// returns the new status. Moonraker refuses while printing or updating.
  Future<MoonrakerUpdateStatus> refreshUpdates({String? name}) =>
      guardRest(() async {
        final response = await _rest.post(
          'machine/update/refresh',
          body: name == null ? null : RestBody.json({'name': name}),
        );
        return MoonrakerUpdateStatus.fromJson(
          MoonrakerParsing.result<Map<String, dynamic>>(
            response.ensureSuccess().json,
          ),
        );
      });

  /// How long [upgrade], [recover] and [rollback] may take: Moonraker
  /// answers when the update is done.
  static const updateTimeout = Duration(minutes: 30);

  /// Updates [name] to its latest version, or all software when `null`.
  /// Moonraker refuses while printing; it restarts the updated services.
  /// Follow the progress with [updateResponses].
  Future<void> upgrade({String? name, Duration timeout = updateTimeout}) =>
      _updateAction('machine/update/upgrade', {
        if (name != null) 'name': _softwareName(name),
      }, timeout);

  /// Repairs the repository of [name]: `git reset`, or a new clone when
  /// [hard].
  Future<void> recover(
    String name, {
    bool hard = false,
    Duration timeout = updateTimeout,
  }) => _updateAction('machine/update/recover', {
    'name': _softwareName(name),
    'hard': hard,
  }, timeout);

  /// Goes back to the version of [name] before its last update.
  Future<void> rollback(String name, {Duration timeout = updateTimeout}) =>
      _updateAction('machine/update/rollback', {
        'name': _softwareName(name),
      }, timeout);

  Future<void> _updateAction(
    String path,
    Map<String, Object?> body,
    Duration timeout,
  ) => guardRest(() async {
    (await _rest.post(
      path,
      body: RestBody.json(body),
      timeout: timeout,
    )).ensureSuccess();
  });

  static String _softwareName(String name) {
    if (name.trim().isEmpty) {
      throw ArgumentError.value(name, 'name', 'must not be empty');
    }
    return name.trim();
  }

  /// Progress messages of running updates (`notify_update_response`) on
  /// [session].
  Stream<MoonrakerUpdateResponse> updateResponses(MoonrakerSession session) =>
      _notifications(
        session,
        'notify_update_response',
      ).map(MoonrakerUpdateResponse.fromJson);

  /// Changes of the file list (`notify_filelist_changed`) on [session], of
  /// every root; see [MoonrakerFileListChange.touchesGcodes].
  Stream<MoonrakerFileListChange> fileListChanges(MoonrakerSession session) =>
      _notifications(
        session,
        'notify_filelist_changed',
      ).map(MoonrakerFileListChange.fromJson);

  /// The configured power devices.
  Future<List<MoonrakerPowerDevice>> powerDevices() => guardRest(() async {
    final result = await _result<Map<String, dynamic>>(
      'machine/device_power/devices',
    );
    return [
      for (final device
          in (result['devices'] as List<dynamic>? ?? const [])
              .whereType<Map<String, dynamic>>())
        MoonrakerPowerDevice.fromJson(device),
    ];
  });

  /// Switches the power device [device] and returns its new state.
  /// Moonraker refuses devices locked while printing.
  Future<MoonrakerPowerState> setPower(
    String device,
    MoonrakerPowerAction action,
  ) => guardRest(() async {
    final response = await _rest.post(
      'machine/device_power/device',
      body: RestBody.json({'device': device, 'action': action.name}),
    );
    final result = MoonrakerParsing.result<Map<String, dynamic>>(
      response.ensureSuccess().json,
    );
    return MoonrakerPowerState.parse(result[device]);
  });

  /// Host load updates (`notify_proc_stat_update`, about every second) on
  /// [session].
  Stream<MoonrakerProcStats> procStatChanges(MoonrakerSession session) =>
      _notifications(
        session,
        'notify_proc_stat_update',
      ).map(MoonrakerProcStats.fromJson);

  /// Changed service states (`notify_service_state_changed`) on
  /// [session].
  Stream<Map<String, MoonrakerServiceState>> serviceStateChanges(
    MoonrakerSession session,
  ) => _notifications(session, 'notify_service_state_changed').map(
    (json) => {
      for (final MapEntry(:key, :value) in json.entries)
        if (value is Map<String, dynamic>)
          key: MoonrakerServiceState.fromJson(value),
    },
  );

  /// The update status after each refresh (`notify_update_refreshed`) on
  /// [session].
  Stream<MoonrakerUpdateStatus> updateRefreshes(MoonrakerSession session) =>
      _notifications(
        session,
        'notify_update_refreshed',
      ).map(MoonrakerUpdateStatus.fromJson);

  /// Power devices whose state changed (`notify_power_changed`) on
  /// [session].
  Stream<MoonrakerPowerDevice> powerChanges(MoonrakerSession session) =>
      _notifications(
        session,
        'notify_power_changed',
      ).map(MoonrakerPowerDevice.fromJson);

  /// The first parameter of each [method] notification on [session].
  Stream<Map<String, dynamic>> _notifications(
    MoonrakerSession session,
    String method,
  ) => session.notifications
      .where((n) => n.method == method)
      .expand(
        (n) => [
          for (final p in n.params.take(1))
            if (p is Map<String, dynamic>) p,
        ],
      );

  /// Content and state of the job queue.
  Future<MoonrakerJobQueue> jobQueue() => guardRest(() async {
    final result = await _result<Map<String, dynamic>>(
      'server/job_queue/status',
    );
    return MoonrakerJobQueue.fromJson(result);
  });

  /// Adds [paths] (relative to the `gcodes` root, repeats allowed) to the
  /// end of the queue; with [replace] the queue is cleared first. Moonraker
  /// refuses the whole request if a file does not exist.
  Future<MoonrakerJobQueue> enqueue(
    List<String> paths, {
    bool replace = false,
  }) {
    if (paths.isEmpty) {
      throw ArgumentError.value(paths, 'paths', 'must not be empty');
    }
    final files = [for (final p in paths) gcodesPath(p)];
    return _queueRequest(
      () => _rest.post(
        'server/job_queue/job',
        body: RestBody.json({'filenames': files, 'reset': replace}),
      ),
    );
  }

  /// Removes the queue entries [ids] ([MoonrakerQueuedJob.id]); unknown ids
  /// are ignored.
  Future<MoonrakerJobQueue> dequeue(List<String> ids) {
    if (ids.isEmpty) {
      throw ArgumentError.value(ids, 'ids', 'must not be empty');
    }
    for (final id in ids) {
      gcodeWord(id, 'ids');
    }
    return _queueRequest(
      () => _rest.delete(
        'server/job_queue/job',
        query: {'job_ids': ids.join(',')},
      ),
    );
  }

  /// Removes all jobs from the queue.
  Future<MoonrakerJobQueue> clearQueue() => _queueRequest(
    () => _rest.delete('server/job_queue/job', query: {'all': 'true'}),
  );

  /// Starts the queue: the next job is loaded now if the printer is idle.
  Future<MoonrakerJobQueue> startQueue() =>
      _queueRequest(() => _rest.post('server/job_queue/start'));

  /// Pauses the queue: no further job is loaded. A running print goes on.
  Future<MoonrakerJobQueue> pauseQueue() =>
      _queueRequest(() => _rest.post('server/job_queue/pause'));

  /// Moves the queue entry [id] to the front.
  Future<MoonrakerJobQueue> jumpQueue(String id) => _queueRequest(
    () => _rest.post(
      'server/job_queue/jump',
      query: {'job_id': gcodeWord(id, 'id')},
    ),
  );

  Future<MoonrakerJobQueue> _queueRequest(
    Future<RestResponse> Function() send,
  ) => guardRest(() async {
    final response = await send();
    return MoonrakerJobQueue.fromJson(
      MoonrakerParsing.result<Map<String, dynamic>>(
        response.ensureSuccess().json,
      ),
    );
  });

  /// Changes of the job queue (`notify_job_queue_changed`) on [session].
  Stream<MoonrakerJobQueueEvent> jobQueueChanges(MoonrakerSession session) =>
      session.notifications
          .where((n) => n.method == 'notify_job_queue_changed')
          .expand(
            (n) => [
              for (final p in n.params.take(1))
                if (p is Map<String, dynamic>)
                  MoonrakerJobQueueEvent.fromJson(p),
            ],
          );

  /// Stops the printer at once (like `M112`): Klipper shuts down and
  /// needs a [firmwareRestart] afterwards.
  Future<void> emergencyStop() =>
      guardRest(() => _post('printer/emergency_stop'));

  /// Reloads Klipper and its configuration without resetting the MCUs
  /// (`RESTART`).
  Future<void> hostRestart() => guardRest(() => _post('printer/restart'));

  /// Restarts Klipper and resets the MCUs (`FIRMWARE_RESTART`), for
  /// example after an [emergencyStop].
  Future<void> firmwareRestart() =>
      guardRest(() => _post('printer/firmware_restart'));

  /// Homes [axes], or all axes if [axes] is empty (`G28`).
  Future<void> home([Set<KlipperAxis> axes = const {}]) => sendGcode(
    [
      'G28',
      for (final axis in KlipperAxis.values)
        if (axes.contains(axis)) axis.name.toUpperCase(),
    ].join(' '),
  );

  /// Moves the toolhead by (or with [relative] `false` to) [x], [y], [z]
  /// in mm and extrudes [e] mm (negative retracts), with [feedrate] in
  /// mm/s.
  ///
  /// The move runs between `SAVE_GCODE_STATE` and `RESTORE_GCODE_STATE`,
  /// so the positioning mode of a print is kept. Throws an
  /// [ArgumentError] without any axis or for values that are not finite.
  Future<void> moveToolhead({
    double? x,
    double? y,
    double? z,
    double? e,
    double? feedrate,
    bool relative = true,
  }) => sendGcode(
    moveScript(x: x, y: y, z: z, e: e, feedrate: feedrate, relative: relative),
  );

  /// Sets the speed factor, 1 meaning 100 % (`M220`).
  Future<void> setSpeedFactor(double factor) =>
      sendGcode('M220 S${_percent(factor, 'factor')}');

  /// Sets the flow (extrusion) factor, 1 meaning 100 % (`M221`).
  Future<void> setFlowFactor(double factor) =>
      sendGcode('M221 S${_percent(factor, 'factor')}');

  static int _percent(double factor, String name) {
    if (!(factor > 0 && factor <= 10)) {
      throw ArgumentError.value(factor, name, 'must be above 0 and up to 10');
    }
    return (factor * 100).round();
  }

  /// Sets the `fan_generic` fan [fan] (for example `fan_generic exhaust`
  /// or `exhaust`) to [speed] from 0 to 1 (`SET_FAN_SPEED`). The part
  /// cooling fan is set with [setFanSpeed].
  Future<void> setFan(String fan, double speed) {
    if (!(speed >= 0 && speed <= 1)) {
      throw ArgumentError.value(speed, 'speed', 'must be from 0 to 1');
    }
    final name = gcodeWord(fan.trim().split(' ').last, 'fan');
    return sendGcode(
      'SET_FAN_SPEED FAN=$name SPEED=${speed.toStringAsFixed(2)}',
    );
  }

  /// Enables or disables the filament sensor [sensor] (for example
  /// `filament_switch_sensor runout` or `runout`) with
  /// `SET_FILAMENT_SENSOR`. A disabled sensor no longer pauses a print
  /// when it runs out.
  Future<void> setFilamentSensor(String sensor, {required bool enabled}) {
    final name = gcodeWord(sensor.trim().split(' ').last, 'sensor');
    return sendGcode(
      'SET_FILAMENT_SENSOR SENSOR=$name ENABLE=${enabled ? 1 : 0}',
    );
  }

  /// The G-code macros of Klipper with their descriptions
  /// (`printer/objects/list` and `printer/gcode/help`).
  Future<List<KlipperMacro>> macros() async {
    final objects = await printerObjects();
    final help = await guardRest(
      () => _result<Map<String, dynamic>>('printer/gcode/help'),
    );
    return [
      for (final name in objects.macros)
        KlipperMacro(
          name,
          description:
              help[name.toUpperCase()] as String? ?? help[name] as String?,
        ),
    ];
  }

  /// Runs the macro [macro] with [params] (`NAME KEY=value`).
  ///
  /// Throws an [ArgumentError] for names or values that could inject
  /// G-code.
  Future<void> runMacro(
    String macro, [
    Map<String, Object> params = const {},
  ]) => sendGcode(macroCall(macro, params));

  /// The last [count] lines (all if `null`) of the console history that
  /// Moonraker keeps, oldest first.
  Future<List<KlipperGcodeLine>> gcodeStore({int? count}) =>
      guardRest(() async {
        final result = await _result<Map<String, dynamic>>(
          'server/gcode_store',
          {'count': ?count},
        );
        return [
          for (final line
              in (result['gcode_store'] as List<dynamic>? ?? const [])
                  .whereType<Map<String, dynamic>>())
            KlipperGcodeLine(
              message: line['message'] as String? ?? '',
              time:
                  MoonrakerParsing.unixDate(line['time']) ??
                  DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
              type: line['type'] == 'command'
                  ? KlipperGcodeLineType.command
                  : KlipperGcodeLineType.response,
            ),
        ];
      });

  /// Answers of Klipper to G-code (`notify_gcode_response`) on [session].
  Stream<String> gcodeResponses(MoonrakerSession session) => session
      .notifications
      .where((n) => n.method == 'notify_gcode_response')
      .expand(
        (n) => [
          for (final p in n.params)
            if (p is String) p,
        ],
      );

  /// Whether each endstop is triggered (`printer/query_endstops/status`).
  Future<Map<String, bool>> queryEndstops() => guardRest(() async {
    final result = await _result<Map<String, dynamic>>(
      'printer/query_endstops/status',
    );
    return {
      for (final MapEntry(:key, :value) in result.entries)
        key: '$value'.toUpperCase() == 'TRIGGERED',
    };
  });

  @override
  Future<List<Webcam>> webcams({String? printerId}) => guardRest(() async {
    final result = await _result<Map<String, dynamic>>('server/webcams/list');
    return MoonrakerParsing.webcams(result, connection.baseUri);
  });

  /// The webcam with the unique id [id] ([Webcam.id]), also if it is
  /// disabled.
  Future<Webcam> webcam(String id) => guardRest(() async {
    final result = await _result<Map<String, dynamic>>('server/webcams/item', {
      'uid': id,
    });
    return MoonrakerParsing.webcam(
      result['webcam'] as Map<String, dynamic>,
      connection.baseUri,
    );
  });

  /// Lets Moonraker resolve the URLs of the webcam [id] and check whether
  /// its snapshot can be loaded.
  ///
  /// The URLs are as seen from the server, so they can name `127.0.0.1`.
  Future<MoonrakerWebcamTest> testWebcam(String id) => guardRest(() async {
    final response = await _rest.post(
      'server/webcams/test',
      query: {'uid': id},
    );
    final result = MoonrakerParsing.result<Map<String, dynamic>>(
      response.ensureSuccess().json,
    );
    return MoonrakerWebcamTest(
      name: result['name'] as String? ?? '',
      snapshotReachable: result['snapshot_reachable'] == true,
      streamUri: resolveWebcamUri(connection.baseUri, result['stream_url']),
      snapshotUri: resolveWebcamUri(connection.baseUri, result['snapshot_url']),
    );
  });

  /// The enabled webcams whenever they change (`notify_webcams_changed`)
  /// on [session].
  Stream<List<Webcam>> webcamChanges(MoonrakerSession session) => session
      .notifications
      .where((n) => n.method == 'notify_webcams_changed')
      .map(
        (n) => switch (n.params) {
          [final Map<String, dynamic> result, ...] => MoonrakerParsing.webcams(
            result,
            connection.baseUri,
          ),
          _ => const <Webcam>[],
        },
      );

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
