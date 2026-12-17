import 'dart:async';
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
/// keeps a history. [watch] polls the device every [pollInterval].
final class PrusaConnectClient implements PrintServerClient {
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
    );
  }

  new _(this.connection, this._rest, this.pollInterval);

  /// Port Prusa Connect listens on unless configured otherwise.
  static const defaultPort = 8080;

  /// mDNS service type the server announces itself with.
  static const mdnsServiceType = '_prusa-connect._tcp';

  /// Page size used when walking paged listings.
  static const _pageSize = 100;

  /// Folder depth [files] descends to at most.
  static const _maxDepth = 16;

  final RestApiClient _rest;

  /// Time between two status requests of [watch].
  final Duration pollInterval;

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
    return result;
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

  /// Status updates by polling the device every [pollInterval].
  @override
  Stream<PrinterStatus> watch({String? printerId}) {
    Timer? timer;
    var active = false;
    var deviceId = printerId;
    late final StreamController<PrinterStatus> controller;

    Future<void> poll() async {
      if (!active || _closed) return;
      try {
        final status = await guardRest(() async {
          deviceId ??= await _deviceId(null);
          return await _status(deviceId);
        });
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

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _rest.close();
  }
}
