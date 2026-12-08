import 'dart:typed_data';

import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:test/test.dart';

class _FakeClient implements PrintServerClient {
  new(this.connection, this.credentials);

  @override
  final ServerConnection connection;
  final PrintServerCredentials credentials;

  @override
  PrintServerType get type => connection.type;

  @override
  Set<PrintServerCapability> get capabilities => {PrintServerCapability.status};

  @override
  Future<ServerInfo> testConnection() async => ServerInfo(type: type);

  @override
  Future<List<RemotePrinter>> printers() async => const [
    RemotePrinter(id: 'default', name: 'Printer'),
  ];

  @override
  Future<List<RemoteFile>> files({String? printerId}) async =>
      throw const PrintServerException.unsupported(PrintServerCapability.files);

  @override
  Future<SlicedFileMetadata?> fileMetadata(RemoteFile file) async => null;

  @override
  Future<Page<PrintJob>> jobHistory({
    String? printerId,
    DateTime? since,
    int limit = 50,
    String? cursor,
  }) async => const Page([]);

  @override
  Future<PrinterStatus> status({String? printerId}) async =>
      const PrinterStatus(printerId: 'default', state: PrinterState.idle);

  @override
  Stream<PrinterStatus> watch({String? printerId}) => const Stream.empty();

  @override
  Future<Uint8List> download(RemoteFile file) async => Uint8List(0);

  @override
  Future<void> close() async {}
}

void main() {
  final connection = ServerConnection(
    id: 'c1',
    type: PrintServerType.moonraker,
    name: 'Voron',
    baseUri: Uri.parse('http://10.0.0.5:7125'),
    authKind: PrintServerAuthKind.login,
    username: 'maker',
  );

  group('ServerConnection', () {
    test('round-trips through JSON without secrets', () {
      final json = connection.toJson();
      expect(json, {
        'id': 'c1',
        'type': 'moonraker',
        'name': 'Voron',
        'baseUri': 'http://10.0.0.5:7125',
        'authKind': 'login',
        'username': 'maker',
      });
      final restored = ServerConnection.fromJson(json);
      expect(restored.toJson(), json);
    });

    test('defaults to no authentication', () {
      final restored = ServerConnection.fromJson({
        'id': 'c2',
        'type': 'octoprint',
        'name': 'Prusa',
        'baseUri': 'http://octopi.local',
      });
      expect(restored.authKind, PrintServerAuthKind.none);
      expect(restored.username, isNull);
    });

    test('copyWith keeps id and type', () {
      final changed = connection.copyWith(name: 'Voron 2.4');
      expect(changed.id, 'c1');
      expect(changed.type, PrintServerType.moonraker);
      expect(changed.name, 'Voron 2.4');
      expect(changed.username, 'maker');
    });
  });

  test('credentials never print their secrets', () {
    const credentials = PrintServerCredentials(
      apiKey: 'key-123',
      password: 'pw',
      token: 'tok',
    );
    expect('$credentials', isNot(contains('key-123')));
    expect('$credentials', isNot(contains('pw')));
    expect('$credentials', isNot(contains('tok')));
  });

  group('SlicedFileMetadata', () {
    test('sums filament of all tools', () {
      const metadata = SlicedFileMetadata(
        filament: [
          FilamentUsage(lengthMm: 1000, weightG: 3),
          FilamentUsage(tool: 1, lengthMm: 500),
        ],
      );
      expect(metadata.totalLengthMm, 1500);
      expect(metadata.totalWeightG, 3);
    });

    test('reports unknown totals as null', () {
      expect(const SlicedFileMetadata().totalLengthMm, isNull);
    });
  });

  test('Page knows whether more items follow', () {
    expect(const Page([1], nextCursor: '50').hasMore, isTrue);
    expect(const Page([1]).hasMore, isFalse);
  });

  group('PrintServerException', () {
    test('unsupported names the capability', () {
      const error = PrintServerException.unsupported(
        PrintServerCapability.jobHistory,
      );
      expect(error.kind, PrintServerErrorKind.unsupported);
      expect(error.toString(), contains('jobHistory'));
    });

    test('toString includes status and message', () {
      const error = PrintServerException(
        PrintServerErrorKind.unauthorized,
        statusCode: 401,
        message: 'Invalid API key',
      );
      expect(
        error.toString(),
        'PrintServerException(unauthorized, 401: Invalid API key)',
      );
    });
  });

  group('PrintServerRegistry', () {
    test('creates clients for registered types', () async {
      final registry = PrintServerRegistry()
        ..register(PrintServerType.moonraker, _FakeClient.new);
      expect(registry.supportedTypes, {PrintServerType.moonraker});
      final client = registry.create(connection);
      expect(client.type, PrintServerType.moonraker);
      expect((await client.status()).state, PrinterState.idle);
      await expectLater(
        client.files(),
        throwsA(
          isA<PrintServerException>().having(
            (e) => e.capability,
            'capability',
            PrintServerCapability.files,
          ),
        ),
      );
    });

    test('throws unsupported for unknown types', () {
      expect(
        () => PrintServerRegistry().create(connection),
        throwsA(
          isA<PrintServerException>().having(
            (e) => e.kind,
            'kind',
            PrintServerErrorKind.unsupported,
          ),
        ),
      );
    });
  });
}
