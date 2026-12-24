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
        return http.Response(
          jsonEncode(answer),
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

  test('reads the quick commands with G-code', () async {
    // Buttons as Repetier-Server 2.0.2 sends them for a new printer.
    answer = {
      'quickCommands': [
        {
          'name': 'Preheat',
          'icon': 'fire',
          'command': 'M104 S200\nM140 S60\n',
          'visibleWhenPrinting': false,
        },
        {'name': '', 'command': 'M117 Hi', 'visibleWhenPrinting': true},
      ],
      'buttonCommands': [
        {
          'name': 'Auto Bed Leveling',
          'command': '',
          'editPermission': '',
          'seePermission': '',
        },
        {'name': 'Home', 'command': 'G28'},
      ],
    };
    final commands = await repetier.quickCommands(printerId: 'mk3');
    expect(commands.map((c) => (c.name, c.gcode, c.icon, c.whilePrinting)), [
      ('Preheat', 'M104 S200\nM140 S60', 'fire', false),
      ('M117 Hi', 'M117 Hi', null, true),
      ('Home', 'G28', null, false),
    ]);

    answer = <String, Object?>{};
    expect(await repetier.quickCommands(printerId: 'mk3'), isEmpty);
  });

  test('lists and runs external commands', () async {
    answer = [
      {'confirm': '', 'id': 0, 'name': 'Start webcam streamer'},
      {'confirm': 'Really shutdown?', 'id': 1, 'name': 'Shutdown'},
    ];
    final [webcam, shutdown] = await repetier.externalCommands(
      printerId: 'mk3',
    );
    expect(webcam.confirm, isNull);
    expect(shutdown.id, 1);
    expect(shutdown.name, 'Shutdown');
    expect(shutdown.confirm, 'Really shutdown?');

    answer = {'ok': true};
    await repetier.runExternalCommand(1, printerId: 'mk3');
    expect(commands().last, [
      'runExternalCommand',
      {'id': 1},
    ]);
  });

  test('lists web calls without URL or body and runs them', () async {
    answer = {
      'list': [
        {
          'content_type': 'application/json',
          'icon': 'light',
          'method': 'POST',
          'name': 'light_on',
          'pos': 2,
          'post': '{"token":"fake-token"}',
          'question': 'Switch the light on?',
          'show_in_menu': true,
          'show_name': 'Light on',
          'slug': 'mk3',
          'url': 'http://home.example/api/light',
        },
      ],
      'ok': true,
    };
    final call = (await repetier.webCalls(printerId: 'mk3')).single;
    expect(call.name, 'light_on');
    expect(call.displayName, 'Light on');
    expect(call.question, 'Switch the light on?');
    expect(call.printerId, 'mk3');
    expect(call.showInMenu, isTrue);
    expect(call.position, 2);
    expect(call.toString(), isNot(contains('home.example')));

    answer = {'ok': true};
    await repetier.executeWebCall(
      'light_on',
      params: ['yes'],
      printerId: 'mk3',
    );
    expect(commands().last, [
      'webCallExecute',
      {
        'name': 'light_on',
        'params': ['yes'],
      },
    ]);
  });

  test('lists GPIO pins', () async {
    answer = {
      'list': [
        {
          'description': 'Enclosure light',
          'display': 'Light',
          'name': 'light',
          'securityQuestion': true,
          'showInMenu': true,
          'slug': '',
          'state': false,
          'uuid': '00000000-0000-4000-8000-000000000003',
        },
      ],
      'ok': true,
    };
    final pin = (await repetier.gpioPins(printerId: 'mk3')).single;
    expect(pin.name, 'light');
    expect(pin.displayName, 'Light');
    expect(pin.description, 'Enclosure light');
    expect(pin.state, isFalse);
    expect(pin.printerId, isNull);
    expect(pin.confirm, isTrue);
    expect(pin.uuid, '00000000-0000-4000-8000-000000000003');
    expect(commands().single, ['GPIOGetList', <String, Object?>{}]);
  });

  test('reads and runs scripts, sets shutdown after print', () async {
    answer = {'name': 'pause', 'script': 'G91\nG1 Z5\nG90'};
    final script = await repetier.script('pause', printerId: 'mk3');
    expect(script.name, 'pause');
    expect(script.content, 'G91\nG1 Z5\nG90');

    answer = {'ok': true};
    await repetier.runScript('pause', printerId: 'mk3');
    await repetier.setShutdownAfterPrint(true, printerId: 'mk3');
    expect(commands(), [
      [
        'getScript',
        {'name': 'pause'},
      ],
      [
        'runScript',
        {'script': 'pause'},
      ],
      [
        'setShutdownAfterPrint',
        {'shutdown': 'true'},
      ],
    ]);
  });

  test('reads the console log from an id', () async {
    answer = {
      'lastid': 2003,
      'lines': [
        {'id': 2002, 'text': 'N533 M105', 'time': '19:55:51', 'type': 1},
        {'id': 2003, 'text': 'ok 533', 'time': '19:55:51', 'type': 2},
      ],
      'state': <String, Object?>{},
    };
    final log = await repetier.consoleLog(start: 2001, printerId: 'mk3');
    expect(log.lastId, 2003);
    final [command, reply] = log.lines;
    expect(command.isCommand, isTrue);
    expect(command.text, 'N533 M105');
    expect(command.time, '19:55:51');
    expect(reply.isCommand, isFalse);
    expect(commands().single, [
      'response',
      {'start': 2001, 'filter': 15},
    ]);

    await repetier.consoleLog(filter: 3, printerId: 'mk3');
    expect(commands().last, [
      'response',
      {'start': 0, 'filter': 3},
    ]);
  });

  test('reads the console log of Repetier-Server 2.0', () async {
    // 2.0.2 ignores `start` and prefixes the time.
    Map<String, Object?> line(int id, String time, String text, int type) => {
      'id': id,
      'time': time,
      'text': text,
      'type': type,
    };
    answer = {
      'lastid': 27234,
      'lines': [
        line(27226, 'Recv:13:05:29.380', 'T:20.00 /0.00 @:0', 2),
        line(27227, 'Send:13:05:30.160', 'N57 M115', 1),
        line(27229, 'Recv:13:05:30.168', 'PrinterMode:FFF', 4),
        line(27234, 'Recv:13:05:30.168', 'ok 57', 2),
      ],
      'state': <String, Object?>{},
    };
    final log = await repetier.consoleLog(start: 27226, printerId: 'mk3');
    expect(log.lines.map((l) => l.id), [27227, 27229, 27234]);
    expect(log.lines.map((l) => l.time), ['13:05:30', '13:05:30', '13:05:30']);
    expect(log.lines.map((l) => l.isCommand), [true, false, false]);
    expect(log.lastId, 27234);
  });

  test('rejects invalid arguments before any request', () {
    expect(() => repetier.runExternalCommand(-1), throwsRangeError);
    expect(() => repetier.executeWebCall(''), throwsArgumentError);
    expect(() => repetier.script(''), throwsArgumentError);
    expect(() => repetier.runScript(''), throwsArgumentError);
    expect(() => repetier.consoleLog(start: -1), throwsRangeError);
    expect(requests, isEmpty);
  });

  test('a refused web call is a server error', () async {
    answer = {'ok': false};
    await expectLater(
      repetier.executeWebCall('light_on', printerId: 'mk3'),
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
