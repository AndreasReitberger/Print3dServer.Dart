import 'dart:async';
import 'dart:io';

import 'package:ar_rest_api_client/ar_rest_api_client.dart';
import 'package:ar_rest_api_client/testing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_core/src/connection.dart';
import 'package:print3d_server_core/src/contract/matchers.dart';
import 'package:print3d_server_core/src/control.dart';
import 'package:print3d_server_core/src/enums.dart';
import 'package:print3d_server_core/src/exceptions.dart';
import 'package:print3d_server_core/src/models.dart';
import 'package:print3d_server_core/src/print_server_client.dart';
import 'package:test/test.dart';

/// Secrets the suite hands to connectors. No error message may contain
/// them.
const contractCredentials = PrintServerCredentials(
  apiKey: 'contract-api-key-0d9f',
  password: 'contract-password-7c1e',
  token: 'contract-token-52ab',
  refreshToken: 'contract-refresh-93c4',
);

/// What the suite passes to a connector to build a client.
///
/// Connectors must send all requests through [httpClient], use [timeout]
/// per request and [retry] as retry policy.
final class ContractSetup {
  /// Creates a setup.
  new({
    required this.connection,
    required this.credentials,
    required this.httpClient,
    required this.timeout,
    RetryPolicy? retry,
  }) : retry = retry ?? RetryPolicy.none;

  /// Connection to talk to. Its host matches the recorded fixtures.
  final ServerConnection connection;

  /// Credentials; see [contractCredentials].
  final PrintServerCredentials credentials;

  /// HTTP client answering from fixtures or simulating failures.
  final http.Client httpClient;

  /// Timeout per request.
  final Duration timeout;

  /// Retry policy; the suite disables retries to keep error tests fast.
  final RetryPolicy retry;
}

/// Builds the connector under test.
typedef ContractClientFactory = PrintServerClient Function(ContractSetup setup);

/// What the fixtures of one server version contain.
///
/// Leave a value `null` to skip its check.
final class ContractExpectations {
  /// Creates expectations.
  const new({
    this.serverVersion,
    this.printerIds = const [],
    this.minFiles = 0,
    this.metadataPath,
    this.downloadPath,
    this.jobCount,
    this.historyPageSize = 2,
  });

  /// Version reported by `testConnection()`.
  final String? serverVersion;

  /// Printer ids that `printers()` must return (others are allowed).
  final List<String> printerIds;

  /// Minimum number of files `files()` returns for the first printer.
  final int minFiles;

  /// Path of a file with slicer metadata (capability `fileMetadata`).
  final String? metadataPath;

  /// Path of a file to download (capability `download`).
  final String? downloadPath;

  /// Total number of jobs in the history (capability `jobHistory`).
  final int? jobCount;

  /// Page size used to walk the history; fixtures must cover its pages.
  final int historyPageSize;
}

/// Registers the contract tests for a connector.
///
/// [fixturesDirectory] holds one folder per server version, for example
/// `test/fixtures/moonraker` with `v0.9/` and `v0.10/`; [versions] maps each
/// folder name to what its fixtures contain. Each folder is loaded with
/// `FixtureClient.fromDirectory`; a test fails if the connector sends a
/// request no fixture answers.
///
/// The error tests (401, 403, 5xx, invalid JSON, unreachable, timeout,
/// unsupported capabilities, no secrets in messages) need no fixtures.
void runPrintServerContract({
  required PrintServerType type,
  required ContractClientFactory create,
  required String fixturesDirectory,
  required Map<String, ContractExpectations> versions,
  Uri? baseUri,
  PrintServerAuthKind authKind = PrintServerAuthKind.apiKey,
}) {
  final connection = ServerConnection(
    id: 'contract',
    type: type,
    name: 'Contract test',
    baseUri: baseUri ?? Uri.parse('http://printer.local'),
    authKind: authKind,
    username: authKind == PrintServerAuthKind.login ? 'maker' : null,
  );

  group('${type.name} contract', () {
    for (final MapEntry(key: version, value: expectations)
        in versions.entries) {
      group(version, () {
        _fixtureTests(
          type: type,
          create: create,
          connection: connection,
          directory: '$fixturesDirectory/$version',
          expectations: expectations,
        );
      });
    }
    group('errors', () {
      _errorTests(type: type, create: create, connection: connection);
    });
  });
}

void _fixtureTests({
  required PrintServerType type,
  required ContractClientFactory create,
  required ServerConnection connection,
  required String directory,
  required ContractExpectations expectations,
}) {
  late FixtureClient http;
  late PrintServerClient client;

  setUp(() {
    if (!Directory(directory).existsSync()) {
      fail('Fixture directory $directory does not exist');
    }
    http = FixtureClient.fromDirectory(directory);
    client = create(
      ContractSetup(
        connection: connection,
        credentials: contractCredentials,
        httpClient: http,
        timeout: const Duration(seconds: 5),
      ),
    );
  });

  tearDown(() async {
    await client.close();
    expect(
      http.unmatched.map((r) => '${r.method} ${r.url.path}'),
      isEmpty,
      reason: 'Requests without fixture in $directory',
    );
  });

  bool has(PrintServerCapability capability) =>
      client.capabilities.contains(capability);

  Future<RemotePrinter> firstPrinter() async => (await client.printers()).first;

  test('client reports its type', () {
    expect(client.type, type);
    expect(client.connection.type, type);
  });

  test('testConnection reports the server', () async {
    final info = await client.testConnection();
    expect(info.type, type);
    expect(info.authenticated, isTrue);
    if (expectations.serverVersion case final version?) {
      expect(info.version, version);
    }
  });

  test('printers returns unique ids', () async {
    final printers = await client.printers();
    expect(printers, isNotEmpty);
    final ids = printers.map((p) => p.id).toList();
    expect(ids.toSet(), hasLength(ids.length), reason: 'duplicate ids');
    expect(ids, containsAll(expectations.printerIds));
    if (!has(PrintServerCapability.multiplePrinters)) {
      expect(printers, hasLength(1));
    }
  });

  test('files lists unique paths', () async {
    if (!has(PrintServerCapability.files)) {
      markTestSkipped('capability files not offered');
      return;
    }
    final printer = await firstPrinter();
    final files = await client.files(printerId: printer.id);
    expect(files.length, greaterThanOrEqualTo(expectations.minFiles));
    for (final file in files) {
      expect(file.path, isNotEmpty);
      expect(file.name, isNotEmpty);
      if (file.size case final size?) expect(size, isNonNegative);
    }
    final keys = files.map((f) => '${f.printerId}/${f.path}').toList();
    expect(keys.toSet(), hasLength(keys.length), reason: 'duplicate files');
  });

  test('fileMetadata reads slicer data', () async {
    final path = expectations.metadataPath;
    if (!has(PrintServerCapability.fileMetadata) || path == null) {
      markTestSkipped('capability fileMetadata or metadataPath missing');
      return;
    }
    final file = await _findFile(client, await firstPrinter(), path);
    final metadata = await client.fileMetadata(file);
    expect(metadata, isNotNull);
    expect(
      metadata!.estimatedPrintTime != null || metadata.filament.isNotEmpty,
      isTrue,
      reason: 'neither print time nor filament usage',
    );
    if (metadata.estimatedPrintTime case final time?) {
      expect(time, greaterThan(Duration.zero));
    }
    if (metadata.totalLengthMm case final length?) {
      expect(length, greaterThan(0));
    }
    for (final thumbnail in metadata.thumbnails) {
      expect(thumbnail.width, isNonNegative);
      expect(thumbnail.height, isNonNegative);
      expect(thumbnail.path != null || thumbnail.bytes != null, isTrue);
    }
  });

  test('download returns the file', () async {
    final path = expectations.downloadPath;
    if (!has(PrintServerCapability.download) || path == null) {
      markTestSkipped('capability download or downloadPath missing');
      return;
    }
    final file = await _findFile(client, await firstPrinter(), path);
    expect(await client.download(file), isNotEmpty);
  });

  test('jobHistory pages newest first without duplicates', () async {
    if (!has(PrintServerCapability.jobHistory)) {
      markTestSkipped('capability jobHistory not offered');
      return;
    }
    final limit = expectations.historyPageSize;
    final jobs = <PrintJob>[];
    String? cursor;
    var pages = 0;
    do {
      final page = await client.jobHistory(limit: limit, cursor: cursor);
      expect(page.items.length, lessThanOrEqualTo(limit));
      jobs.addAll(page.items);
      cursor = page.nextCursor;
      if (expectations.jobCount case final count?) {
        if (page.total != null) expect(page.total, count);
      }
      pages++;
      expect(pages, lessThan(100), reason: 'history does not end');
    } while (cursor != null);

    final ids = jobs.map((j) => j.id).toList();
    expect(ids.toSet(), hasLength(ids.length), reason: 'duplicate jobs');
    if (expectations.jobCount case final count?) expect(jobs, hasLength(count));
    final starts = jobs.map((j) => j.startedAt).whereType<DateTime>().toList();
    for (var i = 1; i < starts.length; i++) {
      expect(
        starts[i].isAfter(starts[i - 1]),
        isFalse,
        reason: 'jobs are not newest first',
      );
    }
  });

  test('status reports the printer', () async {
    if (!has(PrintServerCapability.status)) {
      markTestSkipped('capability status not offered');
      return;
    }
    final printer = await firstPrinter();
    final status = await client.status(printerId: printer.id);
    expect(status.printerId, printer.id);
    if (status.progress case final progress?) {
      expect(progress, inInclusiveRange(0, 1));
    }
  });
}

Future<RemoteFile> _findFile(
  PrintServerClient client,
  RemotePrinter printer,
  String path,
) async {
  final files = await client.files(printerId: printer.id);
  return files.firstWhere(
    (f) => f.path == path,
    orElse: () => fail('files() does not list $path'),
  );
}

void _errorTests({
  required PrintServerType type,
  required ContractClientFactory create,
  required ServerConnection connection,
}) {
  PrintServerClient clientFor(
    http.Client httpClient, {
    Duration timeout = const Duration(seconds: 5),
  }) {
    final client = create(
      ContractSetup(
        connection: connection,
        credentials: contractCredentials,
        httpClient: httpClient,
        timeout: timeout,
      ),
    );
    addTearDown(client.close);
    return client;
  }

  MockClient answering(int status, [String body = '{}']) => MockClient(
    (request) async => http.Response(
      body,
      status,
      headers: {'content-type': 'application/json'},
    ),
  );

  Future<void> expectFailure(
    PrintServerClient client,
    PrintServerErrorKind kind, {
    int? statusCode,
  }) async {
    final error = await client.testConnection().then<Object?>(
      (_) => null,
      onError: (Object e) => e,
    );
    expect(error, isPrintServerException(kind, statusCode: statusCode));
    _expectNoSecrets(error!);
  }

  test('rejected credentials are unauthorized', () async {
    await expectFailure(
      clientFor(answering(401)),
      PrintServerErrorKind.unauthorized,
      statusCode: 401,
    );
  });

  test('missing permission is forbidden', () async {
    await expectFailure(
      clientFor(answering(403)),
      PrintServerErrorKind.forbidden,
      statusCode: 403,
    );
  });

  test('server errors are server failures', () async {
    await expectFailure(
      clientFor(answering(500, '{"error": "boom"}')),
      PrintServerErrorKind.server,
      statusCode: 500,
    );
  });

  test('invalid JSON is a bad response', () async {
    await expectFailure(
      clientFor(answering(200, '<html>not json')),
      PrintServerErrorKind.badResponse,
    );
  });

  test('unexpected JSON is a bad response', () async {
    await expectFailure(
      clientFor(answering(200, '[1, 2, 3]')),
      PrintServerErrorKind.badResponse,
    );
  });

  test('refused connections are unreachable', () async {
    await expectFailure(
      clientFor(MockClient((_) async => throw http.ClientException('refused'))),
      PrintServerErrorKind.unreachable,
    );
  });

  test('slow servers time out', () async {
    final pending = Completer<http.Response>();
    addTearDown(() {
      if (!pending.isCompleted) pending.complete(http.Response('', 500));
    });
    await expectFailure(
      clientFor(
        MockClient((_) => pending.future),
        timeout: const Duration(milliseconds: 50),
      ),
      PrintServerErrorKind.timeout,
    );
  });

  test('unsupported capabilities throw before any request', () async {
    final httpClient = MockClient(
      (request) async => fail('unexpected request ${request.url.path}'),
    );
    final client = clientFor(httpClient);
    const file = RemoteFile(path: 'contract.gcode', name: 'contract.gcode');
    final calls = <PrintServerCapability, Future<Object?> Function()>{
      PrintServerCapability.files: client.files,
      PrintServerCapability.fileMetadata: () => client.fileMetadata(file),
      PrintServerCapability.jobHistory: client.jobHistory,
      PrintServerCapability.status: client.status,
      PrintServerCapability.liveStatus: () => client.watch().first,
      PrintServerCapability.download: () => client.download(file),
    };
    for (final MapEntry(key: capability, value: call) in calls.entries) {
      if (client.capabilities.contains(capability)) continue;
      await expectLater(
        call(),
        throwsPrintServerException(
          PrintServerErrorKind.unsupported,
          capability: capability,
        ),
        reason: '${capability.name} is not offered',
      );
    }
  });

  test('control capabilities come with PrintServerControl', () async {
    final client = clientFor(answering(404));
    final offersControl =
        client.capabilities.contains(PrintServerCapability.control) ||
        client.capabilities.contains(PrintServerCapability.webcam);
    if (offersControl) expect(client, isA<PrintServerControl>());
    await client.close();
  });

  test('watch opens nothing before it is listened to', () async {
    final httpClient = MockClient(
      (request) async => fail('unexpected request ${request.url.path}'),
    );
    final client = clientFor(httpClient);
    final stream = client.watch();
    await pumpEventQueue();
    expect(stream, isA<Stream<PrinterStatus>>());
    await client.close();
  });

  test('close can be called twice', () async {
    final client = clientFor(answering(404));
    await client.close();
    await client.close();
  });
}

void _expectNoSecrets(Object error) {
  final texts = [
    error.toString(),
    if (error is PrintServerException) ...[
      ?error.message,
      ?error.cause?.toString(),
    ],
  ];
  final secrets = [
    contractCredentials.apiKey,
    contractCredentials.password,
    contractCredentials.token,
    contractCredentials.refreshToken,
  ].whereType<String>();
  for (final text in texts) {
    for (final secret in secrets) {
      expect(text, isNot(contains(secret)), reason: 'secret in error text');
    }
  }
}
