import 'dart:convert';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    show ReconnectPolicy;
import 'package:ar_rest_api_client/testing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_moonraker/print3d_server_moonraker.dart';
import 'package:test/test.dart';

/// Queue status shaped after the Moonraker documentation
/// (docs/external_api/job_queue.md), not recorded from a device.
Map<String, dynamic> _status({String state = 'ready'}) => {
  'queued_jobs': [
    {
      'filename': 'job1.gcode',
      'job_id': '0000000066D99C90',
      'time_added': 1636151050.5,
      'time_in_queue': 21.25,
    },
    {
      'filename': 'subdir/job3.gcode',
      'job_id': '0000000066D99D80',
      'time_added': 1636151050.75,
      'time_in_queue': 21.5,
    },
  ],
  'queue_state': state,
};

void main() {
  final connection = ServerConnection(
    id: 'voron',
    type: PrintServerType.moonraker,
    name: 'Voron 2.4',
    baseUri: Uri.parse('http://printer.local:7125/'),
  );
  late List<http.Request> requests;
  late FakeWebSocketServer server;

  setUp(() {
    requests = [];
    server = FakeWebSocketServer();
  });

  MoonrakerClient client({String state = 'ready'}) => MoonrakerClient(
    connection,
    PrintServerCredentials.none,
    webSocketConnector: server.connect,
    httpClient: MockClient((request) async {
      requests.add(request);
      return http.Response(
        jsonEncode({'result': _status(state: state)}),
        200,
        headers: {'content-type': 'application/json'},
      );
    }),
  );

  String sent(http.Request r) => '${r.method} ${r.url.path}';

  test('reads the queue', () async {
    final queue = await client().jobQueue();
    expect(sent(requests.single), 'GET /server/job_queue/status');
    expect(queue.state, MoonrakerQueueState.ready);
    expect(queue.jobs.map((j) => j.path), ['job1.gcode', 'subdir/job3.gcode']);
    final first = queue.jobs.first;
    expect(first.id, '0000000066D99C90');
    expect(
      first.addedAt,
      DateTime.fromMillisecondsSinceEpoch(1636151050500, isUtc: true),
    );
    expect(first.timeInQueue, const Duration(milliseconds: 21250));
  });

  test('enqueues files, also replacing the queue', () async {
    final moonraker = client();
    await moonraker.enqueue(['job1.gcode', '/subdir/job3.gcode/']);
    await moonraker.enqueue(['job1.gcode'], replace: true);
    expect(sent(requests.first), 'POST /server/job_queue/job');
    expect(jsonDecode(requests.first.body), {
      'filenames': ['job1.gcode', 'subdir/job3.gcode'],
      'reset': false,
    });
    expect(jsonDecode(requests.last.body), {
      'filenames': ['job1.gcode'],
      'reset': true,
    });
    expect(() => moonraker.enqueue([]), throwsArgumentError);
    expect(() => moonraker.enqueue(['../x.gcode']), throwsArgumentError);
  });

  test('removes jobs or clears the queue', () async {
    final moonraker = client();
    await moonraker.dequeue(['0000000066D99C90', '0000000066D99D80']);
    await moonraker.clearQueue();
    expect(sent(requests.first), 'DELETE /server/job_queue/job');
    expect(requests.first.url.queryParameters, {
      'job_ids': '0000000066D99C90,0000000066D99D80',
    });
    expect(requests.last.url.queryParameters, {'all': 'true'});
    expect(() => moonraker.dequeue([]), throwsArgumentError);
    expect(() => moonraker.dequeue(['a,b']), throwsArgumentError);
  });

  test('starts, pauses and reorders the queue', () async {
    final moonraker = client(state: 'paused');
    expect((await moonraker.pauseQueue()).state, MoonrakerQueueState.paused);
    await moonraker.startQueue();
    await moonraker.jumpQueue('0000000066D99D80');
    expect(requests.map(sent), [
      'POST /server/job_queue/pause',
      'POST /server/job_queue/start',
      'POST /server/job_queue/jump',
    ]);
    expect(requests.last.url.queryParameters, {'job_id': '0000000066D99D80'});
  });

  test('reports queue changes of a session', () async {
    final moonraker = client();
    final session = moonraker.session(
      reconnect: ReconnectPolicy(baseDelay: Duration.zero, jitter: 0),
    );
    final events = moonraker.jobQueueChanges(session).take(2).toList();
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
    void notify(Object? param) => socket.push({
      'jsonrpc': '2.0',
      'method': 'notify_job_queue_changed',
      'params': [param],
    });
    notify({
      'action': 'state_changed',
      'updated_queue': null,
      'queue_state': 'paused',
    });
    notify({
      'action': 'jobs_added',
      'updated_queue': _status()['queued_jobs'],
      'queue_state': 'ready',
    });
    final [changed, added] = await events;
    expect(changed.action, MoonrakerJobQueueAction.stateChanged);
    expect(changed.state, MoonrakerQueueState.paused);
    expect(changed.jobs, isNull);
    expect(added.action, MoonrakerJobQueueAction.jobsAdded);
    expect(added.jobs, hasLength(2));
    await session.close();
  });
}
