import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_repetier/print3d_server_repetier.dart';
import 'package:test/test.dart';

void main() {
  final connection = ServerConnection(
    id: 'farm',
    type: PrintServerType.repetier,
    name: 'Print farm',
    baseUri: Uri.parse('http://farm.example:3344/'),
  );
  late List<http.Request> requests;
  late Object answer;
  late RepetierClient repetier;

  setUp(() {
    requests = [];
    answer = {'ok': true};
    repetier = RepetierClient(
      connection,
      const PrintServerCredentials(apiKey: 'fake-api-key'),
      httpClient: MockClient((request) async {
        requests.add(request);
        final body = request.url.path == '/printer/list'
            ? {
                'data': [
                  {'slug': 'mk3', 'name': 'MK3', 'online': 1},
                ],
              }
            : answer;
        return http.Response(
          jsonEncode(body),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
  });

  /// Action and decoded data of the POST requests to the printer API.
  List<List<Object?>> commands() => [
    for (final r in requests)
      if (r.method == 'POST')
        [
          r.url.queryParameters['a'],
          jsonDecode(r.url.queryParameters['data']!),
        ],
  ];

  test('lists the job queue', () async {
    answer = {
      'data': [
        {
          'id': 31,
          'name': 'bracket',
          'group': 'parts',
          'state': 'running',
          'length': 482113,
          'created': 1796061840000,
          'printTime': 5421.3,
          'extruderUsage': [6231.5, 0],
          'done': 42.37,
          'repeat': 1,
          'notes': '',
        },
        {'id': 32, 'name': 'benchy', 'state': 'stored'},
      ],
    };
    final [running, waiting] = await repetier.jobQueue(printerId: 'mk3');
    expect(running.id, '31');
    expect(running.isRunning, isTrue);
    expect(running.printerId, 'mk3');
    expect(running.group, 'parts');
    expect(running.size, 482113);
    expect(running.created, DateTime.utc(2026, 11, 30, 18, 4));
    expect(running.estimatedPrintTime!.inSeconds, 5421);
    expect(running.filament.single.lengthMm, 6231.5);
    expect(running.progress, closeTo(0.4237, 1e-9));
    expect(running.notes, isNull);
    expect(
      running.thumbnails.first.path,
      'dyn/render_image?q=jobs&id=31&slug=mk3&t=s',
    );
    expect(waiting.isRunning, isFalse);
    expect(waiting.progress, isNull);
    expect(commands().single, ['listJobs', <String, Object?>{}]);
  });

  test('starts and removes queued jobs', () async {
    await repetier.startQueuedJob('32', printerId: 'mk3');
    await repetier.removeQueuedJob('33', printerId: 'mk3');
    expect(commands(), [
      [
        'startJob',
        {'id': 32},
      ],
      [
        'removeJob',
        {'id': 33},
      ],
    ]);
  });

  test('reads and dismisses messages', () async {
    answer = [
      {
        'id': 4,
        'msg': 'Printer paused: change filament',
        'link': '',
        'slug': 'mk3',
        'date': '2026-12-16 10:00:00',
        'pause': true,
      },
      {'id': 5, 'msg': 'Update available', 'slug': '', 'pause': false},
    ];
    final [pause, update] = await repetier.messages();
    expect(pause.id, 4);
    expect(pause.text, 'Printer paused: change filament');
    expect(pause.link, isNull);
    expect(pause.printerId, 'mk3');
    expect(pause.date, '2026-12-16 10:00:00');
    expect(pause.pausesPrinter, isTrue);
    expect(update.printerId, isNull);

    requests.clear();
    answer = {'ok': true};
    await repetier.dismissMessage(pause, unpause: true);
    await repetier.dismissMessage(update);
    expect(commands(), [
      [
        'removeMessage',
        {'id': 4, 'a': 'unpause'},
      ],
      [
        'removeMessage',
        {'id': 5, 'a': ''},
      ],
    ]);
    expect(requests.first.url.path, '/printer/api/mk3');
  });

  test('rejects invalid job ids before any request', () {
    expect(() => repetier.startQueuedJob('x'), throwsArgumentError);
    expect(() => repetier.removeQueuedJob(''), throwsArgumentError);
    expect(requests, isEmpty);
  });

  test('a refused start is a server error', () async {
    answer = {'ok': false};
    await expectLater(
      repetier.startQueuedJob('1', printerId: 'mk3'),
      throwsA(
        isA<PrintServerException>().having(
          (e) => e.kind,
          'kind',
          PrintServerErrorKind.server,
        ),
      ),
    );
  });
}
