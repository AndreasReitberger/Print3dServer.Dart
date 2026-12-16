import 'dart:convert';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    show ReconnectPolicy;
import 'package:ar_rest_api_client/testing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_moonraker/print3d_server_moonraker.dart';
import 'package:test/test.dart';

/// History entry shaped after the Moonraker documentation
/// (docs/external_api/history.md), not recorded from a device.
Map<String, dynamic> _job({
  String id = '000027',
  String status = 'completed',
  Object? endTime = 1738673900.5,
}) => {
  'job_id': id,
  'exists': true,
  'end_time': endTime,
  'filament_used': 1754.9,
  'filename': 'parts/clip.gcode',
  'metadata': {'filament_type': 'PLA'},
  'print_duration': 1900.0,
  'status': status,
  'start_time': 1738671939.433274,
  'total_duration': 1960.0,
  'user': 'someone',
  'auxiliary_data': <Object?>[],
};

void main() {
  final connection = ServerConnection(
    id: 'voron',
    type: PrintServerType.moonraker,
    name: 'Voron 2.4',
    baseUri: Uri.parse('http://printer.local:7125/'),
  );
  late List<http.Request> requests;
  late Object? Function(http.Request request) answer;
  late FakeWebSocketServer server;

  setUp(() {
    requests = [];
    answer = (_) => {'result': 'ok'};
    server = FakeWebSocketServer();
  });

  MoonrakerClient client() => MoonrakerClient(
    connection,
    PrintServerCredentials.none,
    webSocketConnector: server.connect,
    httpClient: MockClient((request) async {
      requests.add(request);
      return http.Response(
        jsonEncode(answer(request)),
        200,
        headers: {'content-type': 'application/json'},
      );
    }),
  );

  test('reads one job', () async {
    answer = (_) => {
      'result': {'job': _job()},
    };
    final job = await client().job('000027');
    expect(job.id, '000027');
    expect(job.fileName, 'clip.gcode');
    expect(job.filePath, 'parts/clip.gcode');
    expect(job.status, PrintJobStatus.completed);
    expect(job.printDuration, const Duration(seconds: 1900));
    expect(job.filament.single.type, 'PLA');
    final request = requests.single;
    expect(request.method, 'GET');
    expect(request.url.path, '/server/history/job');
    expect(request.url.queryParameters, {'uid': '000027'});
  });

  test('deletes one job or all jobs', () async {
    answer = (_) => {
      'result': {
        'deleted_jobs': ['000027'],
      },
    };
    expect(await client().deleteJob('000027'), ['000027']);
    expect(requests.last.method, 'DELETE');
    expect(requests.last.url.path, '/server/history/job');
    expect(requests.last.url.queryParameters, {'uid': '000027'});

    answer = (_) => {
      'result': {
        'deleted_jobs': ['000000', '000001'],
      },
    };
    expect(await client().clearHistory(), ['000000', '000001']);
    expect(requests.last.method, 'DELETE');
    expect(requests.last.url.queryParameters, {'all': 'true'});
  });

  test('resets the totals and returns the old ones', () async {
    answer = (_) => {
      'result': {
        'last_totals': {
          'total_jobs': 3,
          'total_time': 11748.0,
          'total_print_time': 11348.0,
          'total_filament_used': 11615.7,
          'longest_job': 11665.0,
          'longest_print': 11348.0,
        },
        'last_auxiliary_totals': <Object?>[],
      },
    };
    final totals = await client().resetHistoryTotals();
    expect(totals.totalJobs, 3);
    expect(totals.totalPrintTime, const Duration(seconds: 11348));
    expect(totals.longestJob, const Duration(seconds: 11665));
    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '/server/history/reset_totals');
  });

  test('a missing job fails as not found', () async {
    final moonraker = MoonrakerClient(
      connection,
      PrintServerCredentials.none,
      httpClient: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'error': {'code': 404, 'message': 'Invalid job uid: 999'},
          }),
          404,
          headers: {'content-type': 'application/json'},
        ),
      ),
    );
    await expectLater(
      moonraker.deleteJob('999'),
      throwsA(
        isA<PrintServerException>().having(
          (e) => e.kind,
          'kind',
          PrintServerErrorKind.notFound,
        ),
      ),
    );
  });

  test('reports added and finished jobs of a session', () async {
    final moonraker = client();
    final session = moonraker.session(
      reconnect: ReconnectPolicy(baseDelay: Duration.zero, jitter: 0),
    );
    final events = moonraker.historyChanges(session).take(3).toList();
    final connected = server.onConnection.first;
    final connecting = session.connect();
    final socket = await connected;
    await pumpEventQueue();
    final identify = socket.sentJson.single! as Map<String, dynamic>;
    socket.push({
      'jsonrpc': '2.0',
      'result': {'connection_id': 1},
      'id': identify['id'],
    });
    await connecting;

    void notify(Object? params) => socket.push({
      'jsonrpc': '2.0',
      'method': 'notify_history_changed',
      'params': params,
    });
    notify([
      {'action': 'added', 'job': _job(status: 'in_progress', endTime: null)},
    ]);
    notify(<Object?>[]);
    notify([
      {'action': 'finished', 'job': _job()},
    ]);
    notify([
      {'action': 'archived', 'job': _job(id: '000028')},
    ]);

    final [added, finished, other] = await events;
    expect(added.action, MoonrakerHistoryAction.added);
    expect(added.job.status, PrintJobStatus.inProgress);
    expect(added.job.endedAt, isNull);
    expect(finished.action, MoonrakerHistoryAction.finished);
    expect(finished.job.status, PrintJobStatus.completed);
    expect(other.action, MoonrakerHistoryAction.unknown);
    expect(other.job.id, '000028');
    await session.close();
  });
}
