import 'dart:convert';
import 'dart:typed_data';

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
    baseUri: Uri.parse('http://farm.local:3344/'),
  );
  late List<http.Request> requests;
  var models = <Map<String, Object?>>[];

  setUp(() {
    requests = [];
    models = [];
  });

  RepetierClient client() => RepetierClient(
    connection,
    const PrintServerCredentials(apiKey: 'fake-api-key'),
    httpClient: MockClient((request) async {
      requests.add(request);
      final action = request.url.queryParameters['a'];
      final Object body = switch (action) {
        'listModels' => {'data': models},
        'getPrinterConfig' => {
          'webcams': [
            {
              'pos': 0,
              'dynamicUrl': 'http://{BASEURL}cam',
              'staticUrl': '/printer/cammjpg/mk3?cam=1',
            },
            {
              'pos': 1,
              'orientation': 270,
              'alias': 'Secondary webcam',
              'dynamicUrl': 'http://127.0.0.1/camera?wcid=12345',
              'staticUrl': 'http://localhost/camera?wcid=12345',
            },
            {'dynamicUrl': '', 'staticUrl': ''},
          ],
        },
        _ when request.url.path == '/printer/list' => {
          'data': [
            {'slug': 'mk3', 'name': 'MK3', 'online': 1},
          ],
        },
        _ => <String, Object?>{},
      };
      return http.Response(
        jsonEncode(body),
        200,
        headers: {'content-type': 'application/json'},
      );
    }),
  );

  /// Action and decoded data of the POST requests to the printer API.
  List<List<Object?>> commands() => [
    for (final r in requests)
      if (r.method == 'POST' && r.url.path.startsWith('/printer/api/'))
        [
          r.url.queryParameters['a'],
          jsonDecode(r.url.queryParameters['data']!),
        ],
  ];

  test('is a PrintServerControl with control and webcam', () {
    expect(client(), isA<PrintServerControl>());
    expect(
      client().capabilities,
      containsAll([
        PrintServerCapability.control,
        PrintServerCapability.webcam,
      ]),
    );
  });

  test('controls jobs of a printer', () async {
    final repetier = client();
    await repetier.startPrint(
      const RemoteFile(
        path: 'benchy',
        name: 'benchy',
        printerId: 'mk3',
        serverId: '17',
      ),
    );
    await repetier.pause(printerId: 'mk3');
    await repetier.resume(printerId: 'mk3');
    await repetier.cancel(printerId: 'mk3');
    expect(commands(), [
      [
        'copyModel',
        {'id': 17, 'autostart': true},
      ],
      [
        'send',
        {'cmd': '@pause'},
      ],
      ['continueJob', <String, Object?>{}],
      ['stopJob', <String, Object?>{}],
    ]);
    expect(requests.first.url.path, '/printer/api/mk3');
    expect(requests.first.headers['x-api-key'], 'fake-api-key');
  });

  test('uses the first printer without printerId', () async {
    await client().cancel();
    expect(requests.map((r) => r.url.path), [
      '/printer/list',
      '/printer/api/mk3',
    ]);
  });

  test('sends G-code, temperatures and fan speed', () async {
    final repetier = client();
    await repetier.sendGcode('G28\nM104 S200', printerId: 'mk3');
    await repetier.setTemperature('extruder1', 210.4, printerId: 'mk3');
    await repetier.setTemperature('bed', 60, printerId: 'mk3');
    await repetier.setFanSpeed(0.2, printerId: 'mk3');
    expect(commands(), [
      [
        'send',
        {'cmd': 'G28'},
      ],
      [
        'send',
        {'cmd': 'M104 S200'},
      ],
      [
        'setExtruderTemperature',
        {'temperature': 210, 'extruder': 1},
      ],
      [
        'setBedTemperature',
        {'temperature': 60, 'bedId': 0},
      ],
      [
        'setFanSpeed',
        {'speed': 51, 'fanId': 0},
      ],
    ]);
  });

  test('rejects unknown heaters and files without model id', () {
    final repetier = client();
    expect(() => repetier.setTemperature('nozzle', 40), throwsArgumentError);
    expect(
      repetier.startPrint(const RemoteFile(path: 'x', name: 'x')),
      throwsArgumentError,
    );
  });

  test('uploads a model and starts it', () async {
    models = [
      {'id': 3, 'name': 'clip', 'group': 'parts'},
    ];
    final file = await client().upload(
      'parts/clip.gcode',
      Uint8List.fromList(utf8.encode('G28\n')),
      printerId: 'mk3',
      startPrint: true,
    );
    expect(file.serverId, '3');
    final upload = requests.first;
    expect(upload.url.path, '/printer/model/mk3');
    expect(upload.url.queryParameters, {
      'a': 'upload',
      'name': 'clip.gcode',
      'group': 'parts',
    });
    expect(
      latin1.decode(upload.bodyBytes),
      contains('name="filename"; filename="clip.gcode"'),
    );
    expect(commands().last, [
      'copyModel',
      {'id': 3, 'autostart': true},
    ]);
  });

  test('streams a model upload with progress', () async {
    models = [
      {'id': 4, 'name': 'clip', 'group': '#'},
    ];
    final progress = <int>[];
    final file = await client().uploadStream(
      'clip.gcode',
      Stream.value(utf8.encode('G28\n')),
      length: 4,
      printerId: 'mk3',
      onProgress: (sent, _) => progress.add(sent),
    );
    expect(file.serverId, '4');
    expect(progress, [4]);
    final multipart = latin1.decode(requests.first.bodyBytes);
    expect(multipart, contains('name="filename"; filename="clip.gcode"'));
    expect(multipart, contains('G28\n'));
  });

  test('reads webcams from the printer config', () async {
    final webcams = await client().webcams(printerId: 'mk3');
    expect(webcams, hasLength(2));
    expect(webcams.first.name, 'Webcam 1');
    expect(
      webcams.first.streamUri,
      Uri.parse(
        'http://farm.local:3344/printer/cammjpg/mk3?cam=0&apikey=fake-api-key',
      ),
    );
    expect(
      webcams.first.snapshotUri,
      Uri.parse(
        'http://farm.local:3344/printer/camjpg/mk3?cam=0&apikey=fake-api-key',
      ),
    );
    expect(webcams.first.rotation, 0);
    expect(webcams.last.rotation, 270);
    expect(webcams.last.name, 'Secondary webcam');
    expect(
      webcams.last.streamUri,
      Uri.parse(
        'http://farm.local:3344/printer/cammjpg/mk3?cam=1&apikey=fake-api-key',
      ),
    );
    expect(
      webcams.last.snapshotUri,
      Uri.parse(
        'http://farm.local:3344/printer/camjpg/mk3?cam=1&apikey=fake-api-key',
      ),
    );
  });
}
