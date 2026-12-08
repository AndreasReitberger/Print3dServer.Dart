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
final class RepetierClient implements PrintServerClient {
  /// Creates a client for [connection].
  ///
  /// [httpClient], [timeout] and [retry] are for tests and special setups.
  new(
    this.connection,
    PrintServerCredentials credentials, {
    http.Client? httpClient,
    Duration timeout = const Duration(seconds: 15),
    RetryPolicy? retry,
  }) : _rest = RestApiClient(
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
  var _closed = false;

  @override
  final ServerConnection connection;

  @override
  PrintServerType get type => PrintServerType.repetier;

  @override
  Set<PrintServerCapability> get capabilities => const {
    PrintServerCapability.files,
    PrintServerCapability.fileMetadata,
    PrintServerCapability.thumbnails,
    PrintServerCapability.status,
    PrintServerCapability.multiplePrinters,
  };

  Future<Object?> _get(String path, [Map<String, Object?>? query]) async {
    final json = (await _rest.get(path, query: query)).ensureSuccess().json;
    RepetierParsing.checkError(json);
    return json;
  }

  Future<Object?> _action(String slug, String action) =>
      _get('printer/api/${Uri.encodeComponent(slug)}', {'a': action});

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

  @override
  Stream<PrinterStatus> watch({String? printerId}) => Stream.error(
    const PrintServerException.unsupported(PrintServerCapability.liveStatus),
  );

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
