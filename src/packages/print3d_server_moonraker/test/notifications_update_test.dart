import 'dart:convert';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    show ReconnectPolicy;
import 'package:ar_rest_api_client/testing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_moonraker/print3d_server_moonraker.dart';
import 'package:test/test.dart';

// Notifications and answers shaped after the Moonraker documentation
// (docs/external_api/jsonrpc_notifications.md and update_manager.md), not
// recorded from a device.

void main() {
  final connection = ServerConnection(
    id: 'voron',
    type: PrintServerType.moonraker,
    name: 'Voron 2.4',
    baseUri: Uri.parse('http://printer.local:7125/'),
  );
  late List<http.Request> requests;
  late FakeWebSocketServer server;
  var answer = 200;

  setUp(() {
    requests = [];
    server = FakeWebSocketServer();
    answer = 200;
  });

  MoonrakerClient client() => MoonrakerClient(
    connection,
    PrintServerCredentials.none,
    webSocketConnector: server.connect,
    httpClient: MockClient((request) async {
      requests.add(request);
      return answer == 200
          ? http.Response(
              jsonEncode({'result': 'ok'}),
              200,
              headers: {'content-type': 'application/json'},
            )
          : http.Response(
              jsonEncode({
                'error': {
                  'code': answer,
                  'message': 'Cannot update while printing',
                },
              }),
              answer,
              headers: {'content-type': 'application/json'},
            );
    }),
  );

  /// A connected session and a function that pushes notifications.
  Future<(MoonrakerSession, void Function(String, Object?))> connect(
    MoonrakerClient moonraker,
  ) async {
    final session = moonraker.session(
      reconnect: ReconnectPolicy(baseDelay: Duration.zero, jitter: 0),
    );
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
    return (
      session,
      (String method, Object? param) => socket.push({
        'jsonrpc': '2.0',
        'method': method,
        'params': [param],
      }),
    );
  }

  String sent(http.Request r) => '${r.method} ${r.url.path}';

  test('reports file list changes of a session', () async {
    final moonraker = client();
    final (session, notify) = await connect(moonraker);
    final changes = moonraker.fileListChanges(session).take(3).toList();
    notify('notify_filelist_changed', {
      'item': {
        'root': 'gcodes',
        'path': 'subdir/my_file.gcode',
        'modified': 1676940082.8595376,
        'size': 384096,
        'permissions': 'rw',
      },
      'source_item': {'path': 'testdir/my_file.gcode', 'root': 'gcodes'},
      'action': 'move_file',
    });
    notify('notify_filelist_changed', {
      'item': {'root': 'config', 'path': 'printer.cfg', 'size': 100},
      'action': 'modify_file',
    });
    notify('notify_filelist_changed', {
      'item': {'root': 'gcodes', 'path': 'old'},
      'action': 'delete_dir',
    });
    final [moved, config, deleted] = await changes;
    expect(moved.action, MoonrakerFileListAction.moveFile);
    expect(moved.path, 'subdir/my_file.gcode');
    expect(moved.sourcePath, 'testdir/my_file.gcode');
    expect(moved.size, 384096);
    expect(moved.modified, DateTime.utc(2023, 2, 21, 0, 41, 22, 860));
    expect(moved.touchesGcodes, isTrue);
    expect(config.action, MoonrakerFileListAction.modifyFile);
    expect(config.touchesGcodes, isFalse);
    expect(deleted.action, MoonrakerFileListAction.deleteDir);
    expect(deleted.size, isNull);
    await session.close();
  });

  test('reports update progress and refreshes of a session', () async {
    final moonraker = client();
    final (session, notify) = await connect(moonraker);
    final responses = moonraker.updateResponses(session).take(2).toList();
    final refreshes = moonraker.updateRefreshes(session).first;
    notify('notify_update_response', {
      'application': 'klipper',
      'proc_id': 446461,
      'message': 'Updating Repo...',
      'complete': false,
    });
    notify('notify_update_response', {
      'application': 'klipper',
      'proc_id': 446461,
      'message': 'Update Finished...',
      'complete': true,
    });
    notify('notify_update_refreshed', {
      'busy': false,
      'github_requests_remaining': 57,
      'version_info': {
        'klipper': {
          'name': 'klipper',
          'configured_type': 'git_repo',
          'version': 'v0.12.0-300',
          'remote_version': 'v0.12.0-300',
        },
      },
    });
    final [running, done] = await responses;
    expect(running.application, 'klipper');
    expect(running.processId, 446461);
    expect(running.message, 'Updating Repo...');
    expect(running.complete, isFalse);
    expect(done.complete, isTrue);
    final status = await refreshes;
    expect(status.software.single.name, 'klipper');
    expect(status.githubRequestsRemaining, 57);
    await session.close();
  });

  test('upgrades, recovers and rolls back software', () async {
    final moonraker = client();
    await moonraker.upgrade(name: 'klipper');
    await moonraker.upgrade();
    await moonraker.recover('moonraker', hard: true);
    await moonraker.rollback(' mainsail ');
    expect(requests.map(sent), [
      'POST /machine/update/upgrade',
      'POST /machine/update/upgrade',
      'POST /machine/update/recover',
      'POST /machine/update/rollback',
    ]);
    expect(requests.map((r) => jsonDecode(r.body)), [
      {'name': 'klipper'},
      <String, Object?>{},
      {'name': 'moonraker', 'hard': true},
      {'name': 'mainsail'},
    ]);
    expect(() => moonraker.recover(' '), throwsArgumentError);
    expect(() => moonraker.upgrade(name: ''), throwsArgumentError);
  });

  test('a refused update is an error', () async {
    answer = 400;
    await expectLater(
      client().upgrade(name: 'klipper'),
      throwsA(isA<PrintServerException>()),
    );
  });
}
