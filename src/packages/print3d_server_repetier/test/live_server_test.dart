import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_repetier/print3d_server_repetier.dart';
import 'package:test/test.dart';

void main() {
  final config = _LiveConfig.fromEnvironment();
  final skipReason = config == null
      ? 'Set REPETIER_LIVE_URL and REPETIER_LIVE_API_KEY to run live tests.'
      : false;

  test('the live HTTP guard blocks mutating requests', () async {
    final forwarded = <http.BaseRequest>[];
    final guarded = _ReadOnlyHttpClient(
      'test-key',
      inner: MockClient((request) async {
        forwarded.add(request);
        return http.Response('{}', 200);
      }),
    );
    addTearDown(guarded.close);

    final read = http.Request(
      'POST',
      Uri.https('printer.local', '/printer/api/mk3', {'a': 'listJobs'}),
    )..headers['x-api-key'] = 'test-key';
    expect(read.method, 'POST');
    expect(read.url.pathSegments, ['printer', 'api', 'mk3']);
    expect(read.url.queryParameters, {'a': 'listJobs'});
    expect(read.headers['x-api-key'], 'test-key');
    expect(guarded._isReadOnly(read), isTrue);
    await guarded.send(read);

    final mutation = http.Request(
      'POST',
      Uri.https('printer.local', '/printer/api/mk3', {'a': 'startJob'}),
    )..headers['x-api-key'] = 'test-key';
    expect(() => guarded.send(mutation), throwsStateError);
    final download = http.Request(
      'GET',
      Uri.https('printer.local', '/printer/model/mk3', {
        'a': 'download',
        'id': '12',
      }),
    )..headers['x-api-key'] = 'test-key';
    await guarded.send(download);
    expect(forwarded, hasLength(2));
  });

  group('live Repetier server (read-only)', () {
    test(
      'reads server, printer, file, and status data',
      () => _withClient(config!, (client) async {
        final info = await client.testConnection();
        expect(info.type, PrintServerType.repetier);
        expect(info.authenticated, isTrue);

        final printers = await client.printers();
        expect(printers, isNotEmpty);
        final printer = printers.first;
        final files = await client.files(printerId: printer.id);
        for (final file in files.take(3)) {
          await client.fileMetadata(file);
        }
        final smallFile = files
            .where(
              (file) =>
                  file.size != null &&
                  file.size! > 0 &&
                  file.size! <= _maxDownloadBytes,
            )
            .firstOrNull;
        if (smallFile != null) {
          final bytes = await client.download(smallFile);
          expect(bytes, isNotEmpty);
          expect(bytes.length, lessThanOrEqualTo(_maxDownloadBytes));
        }
        if (files.isNotEmpty) {
          final thumbnails = await client.thumbnails(files.first);
          if (thumbnails.isNotEmpty) {
            await client.thumbnailBytes(thumbnails.first);
          }
        }
        await client.status(printerId: printer.id);
        if (printer.state != PrinterState.offline) {
          await client.printerState(printerId: printer.id);
        }
        await client.webcams(printerId: printer.id);
      }),
      timeout: const Timeout(Duration(minutes: 2)),
      skip: skipReason,
    );

    test(
      'reads history, queue, server extras, and printer configuration',
      () => _withClient(config!, (client) async {
        final printers = await client.printers();
        expect(printers, isNotEmpty);
        final printer = printers.first;
        await client.jobHistory(printerId: printer.id, limit: 1);
        await client.history(printerId: printer.id, limit: 1);
        await client.historySummary(DateTime.now().year, printerId: printer.id);
        await client.jobQueue(printerId: printer.id);
        await client.messages(printerId: printer.id);
        await client.modelGroups(printerId: printer.id);
        await client.freeSpace(printerId: printer.id);
        await client.externalCommands(printerId: printer.id);
        await client.webCalls(printerId: printer.id);
        await client.gpioPins(printerId: printer.id);
        await client.script('start', printerId: printer.id);
      }),
      timeout: const Timeout(Duration(minutes: 2)),
      skip: skipReason,
    );

    test(
      'receives one live status update',
      () => _withClient(config!, (client) async {
        final printers = await client.printers();
        expect(printers, isNotEmpty);
        await client
            .watch(printerId: printers.first.id)
            .first
            .timeout(const Duration(seconds: 20));
      }),
      skip: skipReason,
    );
  });
}

const int _maxDownloadBytes = 1024 * 1024;

Future<void> _withClient(
  _LiveConfig config,
  Future<void> Function(RepetierClient client) testBody,
) async {
  final client = RepetierClient(
    ServerConnection(
      id: 'live-repetier',
      type: PrintServerType.repetier,
      name: 'Live Repetier',
      baseUri: config.baseUri,
      authKind: PrintServerAuthKind.apiKey,
    ),
    PrintServerCredentials(apiKey: config.apiKey),
    httpClient: _ReadOnlyHttpClient(config.apiKey),
  );
  addTearDown(client.close);
  await testBody(client);
}

final class _LiveConfig {
  new(this.baseUri, this.apiKey);

  final Uri baseUri;
  final String apiKey;

  static _LiveConfig? fromEnvironment() {
    final environment = Platform.environment;
    final url = environment['REPETIER_LIVE_URL'];
    final apiKey = environment['REPETIER_LIVE_API_KEY'];
    if (url == null && apiKey == null) return null;
    if (url == null || url.isEmpty || apiKey == null || apiKey.isEmpty) {
      throw StateError('Set both REPETIER_LIVE_URL and REPETIER_LIVE_API_KEY.');
    }

    final uri = Uri.tryParse(url);
    if (uri == null ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        !{'http', 'https'}.contains(uri.scheme)) {
      throw const FormatException(
        'REPETIER_LIVE_URL must be an http(s) URL without credentials, '
        'query, or fragment.',
      );
    }

    if (uri.scheme != 'https' &&
        environment['REPETIER_LIVE_ALLOW_HTTP'] != '1') {
      throw StateError(
        'HTTPS is required. Set REPETIER_LIVE_ALLOW_HTTP=1 only for a '
        'trusted local network.',
      );
    }
    return _LiveConfig(uri, apiKey);
  }
}

final class _ReadOnlyHttpClient extends http.BaseClient {
  new(this._apiKey, {http.Client? inner}) : _inner = inner ?? http.Client();

  final String _apiKey;
  final http.Client _inner;

  static const _readOnlyGetActions = {
    'listModels',
    'stateList',
    'getPrinterConfig',
  };
  static const _readOnlyPostActions = {
    'historyList',
    'historySummary',
    'listJobs',
    'messages',
    'listModelGroups',
    'freeSpace',
    'listExternalCommands',
    'webCallsList',
    'GPIOGetList',
    'getScript',
    'response',
  };

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (request.url.queryParameters.containsKey('apikey') ||
        request.headers['x-api-key'] != _apiKey ||
        !_isReadOnly(request)) {
      throw StateError(
        'Blocked a request outside the live-test read allowlist.',
      );
    }
    request.followRedirects = false;
    return _inner.send(request);
  }

  bool _isReadOnly(http.BaseRequest request) {
    final segments = request.url.pathSegments
        .where((segment) => segment.isNotEmpty)
        .toList();
    final action = request.url.queryParameters['a'];
    if (request.method == 'GET') {
      if (_endsWith(segments, const ['printer', 'info']) ||
          _endsWith(segments, const ['printer', 'list']) ||
          _endsWith(segments, const ['dyn', 'render_image'])) {
        return true;
      }
      if (segments.length >= 3 &&
          segments[segments.length - 3] == 'printer' &&
          segments[segments.length - 2] == 'api' &&
          _readOnlyGetActions.contains(action)) {
        return true;
      }
      if (segments.length >= 3 &&
          segments[segments.length - 3] == 'printer' &&
          segments[segments.length - 2] == 'model' &&
          action == 'download') {
        return true;
      }
      return false;
    }
    return request.method == 'POST' &&
        segments.length >= 3 &&
        segments[segments.length - 3] == 'printer' &&
        segments[segments.length - 2] == 'api' &&
        _readOnlyPostActions.contains(action);
  }

  bool _endsWith(List<String> segments, List<String> suffix) {
    if (segments.length < suffix.length) return false;
    for (var index = 0; index < suffix.length; index++) {
      if (segments[segments.length - suffix.length + index] != suffix[index]) {
        return false;
      }
    }
    return true;
  }

  @override
  void close() {
    _inner.close();
  }
}
