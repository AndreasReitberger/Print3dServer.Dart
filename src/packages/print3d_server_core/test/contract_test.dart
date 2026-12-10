import 'dart:typed_data';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    hide packageName, packageVersion;
import 'package:print3d_server_contract/print3d_server_contract.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:test/test.dart';

/// A minimal connector for an imaginary server, used to test the suite.
final class _SampleClient implements PrintServerClient {
  new(ContractSetup setup)
    : connection = setup.connection,
      _rest = RestApiClient(
        baseUri: setup.connection.baseUri,
        httpClient: setup.httpClient,
        timeout: setup.timeout,
        retry: setup.retry,
        auth: ApiKeyAuth.header(setup.credentials.apiKey ?? ''),
      );

  final RestApiClient _rest;
  var _closed = false;

  @override
  final ServerConnection connection;

  @override
  PrintServerType get type => connection.type;

  @override
  Set<PrintServerCapability> get capabilities => const {
    PrintServerCapability.files,
    PrintServerCapability.fileMetadata,
    PrintServerCapability.jobHistory,
    PrintServerCapability.status,
    PrintServerCapability.multiplePrinters,
  };

  Future<Object?> _get(String path, [Map<String, Object?>? query]) async =>
      (await _rest.get(path, query: query)).ensureSuccess().json;

  @override
  Future<ServerInfo> testConnection() => guardRest(() async {
    final json = (await _get('/api/version'))! as Map<String, dynamic>;
    return ServerInfo(type: type, version: json['version'] as String);
  });

  @override
  Future<List<RemotePrinter>> printers() => guardRest(() async {
    final json = (await _get('/api/printers'))! as List<dynamic>;
    return [
      for (final p in json.cast<Map<String, dynamic>>())
        RemotePrinter(
          id: p['id'] as String,
          name: p['name'] as String,
          state: PrinterState.values.byName(p['state'] as String),
        ),
    ];
  });

  @override
  Future<List<RemoteFile>> files({String? printerId}) => guardRest(() async {
    final json = await _get('/api/files', {'printer': printerId});
    return [
      for (final f in (json! as List<dynamic>).cast<Map<String, dynamic>>())
        RemoteFile(
          path: f['path'] as String,
          name: (f['path'] as String).split('/').last,
          printerId: printerId,
          size: f['size'] as int?,
          modified: DateTime.parse(f['modified'] as String),
        ),
    ];
  });

  @override
  Future<SlicedFileMetadata?> fileMetadata(
    RemoteFile file,
  ) => guardRest(() async {
    final json =
        (await _get('/api/metadata', {'path': file.path}))!
            as Map<String, dynamic>;
    return SlicedFileMetadata(
      slicer: json['slicer'] as String?,
      slicerVersion: json['slicerVersion'] as String?,
      estimatedPrintTime: Duration(seconds: json['printTimeSeconds'] as int),
      layerHeightMm: (json['layerHeight'] as num?)?.toDouble(),
      filament: [
        for (final f
            in (json['filament'] as List<dynamic>).cast<Map<String, dynamic>>())
          FilamentUsage(
            tool: f['tool'] as int,
            lengthMm: (f['lengthMm'] as num?)?.toDouble(),
            weightG: (f['weightG'] as num?)?.toDouble(),
            type: f['type'] as String?,
          ),
      ],
      thumbnails: [
        for (final t
            in (json['thumbnails'] as List<dynamic>)
                .cast<Map<String, dynamic>>())
          Thumbnail(
            width: t['width'] as int,
            height: t['height'] as int,
            path: t['path'] as String?,
          ),
      ],
    );
  });

  @override
  Future<Page<PrintJob>> jobHistory({
    String? printerId,
    DateTime? since,
    int limit = 50,
    String? cursor,
  }) => guardRest(() async {
    final json =
        (await _get('/api/jobs', {'limit': limit, 'cursor': cursor}))!
            as Map<String, dynamic>;
    return Page(
      [
        for (final j
            in (json['jobs'] as List<dynamic>).cast<Map<String, dynamic>>())
          PrintJob(
            id: j['id'] as String,
            fileName: j['file'] as String,
            status: PrintJobStatus.values.byName(j['status'] as String),
            startedAt: DateTime.parse(j['start'] as String),
          ),
      ],
      nextCursor: json['next'] as String?,
      total: json['total'] as int?,
    );
  });

  @override
  Future<PrinterStatus> status({String? printerId}) => guardRest(() async {
    final id = printerId ?? 'voron';
    final json =
        (await _get('/api/printers/$id/status'))! as Map<String, dynamic>;
    return PrinterStatus(
      printerId: id,
      state: PrinterState.values.byName(json['state'] as String),
      fileName: json['file'] as String?,
      progress: (json['progress'] as num?)?.toDouble(),
    );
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

void main() {
  runPrintServerContract(
    type: PrintServerType.repetier,
    create: _SampleClient.new,
    fixturesDirectory: 'test/fixtures/sample',
    versions: const {
      '1.0': ContractExpectations(
        serverVersion: '1.0.3',
        printerIds: ['voron', 'mk4'],
        minFiles: 2,
        metadataPath: 'parts/bracket.gcode',
        jobCount: 5,
      ),
    },
  );

  group('RestException mapping', () {
    final request = RestRequest(
      method: RestMethod.get,
      uri: Uri.parse('http://printer.local/api/files?apikey=secret'),
    );

    test('maps every kind', () {
      final cases = <RestException, PrintServerErrorKind>{
        RestUnauthorizedException(request): PrintServerErrorKind.unauthorized,
        RestNotFoundException(request): PrintServerErrorKind.notFound,
        RestRateLimitedException(request): PrintServerErrorKind.server,
        RestDecodeException(request, message: 'bad', statusCode: 200):
            PrintServerErrorKind.badResponse,
      };
      for (final MapEntry(key: rest, value: kind) in cases.entries) {
        final error = rest.toPrintServerException();
        expect(error.kind, kind);
        expect(error.statusCode, rest.statusCode);
        expect(error.cause, same(rest));
        expect(error.message, 'GET /api/files');
      }
    });

    test('guardRest maps parse errors', () async {
      await expectLater(
        guardRest<void>(() async => throw const FormatException('x')),
        throwsPrintServerException(PrintServerErrorKind.badResponse),
      );
    });
  });
}
