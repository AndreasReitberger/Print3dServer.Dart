import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_contract/print3d_server_contract.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_moonraker/print3d_server_moonraker.dart';
import 'package:test/test.dart';

void main() {
  final connection = ServerConnection(
    id: 'voron',
    type: PrintServerType.moonraker,
    name: 'Voron 2.4',
    baseUri: Uri.parse('http://printer.local:7125/'),
  );
  late List<http.Request> requests;
  late Object? Function(http.Request request) answer;

  setUp(() {
    requests = [];
    answer = (_) => {'result': 'ok'};
  });

  MoonrakerClient client() => MoonrakerClient(
    connection,
    PrintServerCredentials.none,
    httpClient: MockClient((request) async {
      requests.add(request);
      return http.Response(
        jsonEncode(answer(request)),
        200,
        headers: {'content-type': 'application/json'},
      );
    }),
  );

  Object? body(http.Request request) => jsonDecode(request.body);

  test('is a PrintServerControl with control and webcam', () {
    final moonraker = client();
    expect(moonraker, isA<PrintServerControl>());
    expect(
      moonraker.capabilities,
      containsAll([
        PrintServerCapability.control,
        PrintServerCapability.webcam,
      ]),
    );
  });

  test('starts, pauses, resumes and cancels prints', () async {
    final moonraker = client();
    await moonraker.startPrint(
      const RemoteFile(path: 'parts/bracket.gcode', name: 'bracket.gcode'),
    );
    await moonraker.pause();
    await moonraker.resume();
    await moonraker.cancel();
    expect(requests.map((r) => '${r.method} ${r.url.path}'), [
      'POST /printer/print/start',
      'POST /printer/print/pause',
      'POST /printer/print/resume',
      'POST /printer/print/cancel',
    ]);
    expect(body(requests.first), {'filename': 'parts/bracket.gcode'});
  });

  test('sends G-code, temperatures and fan speed', () async {
    final moonraker = client();
    await moonraker.sendGcode('G28');
    await moonraker.setTemperature('extruder', 215);
    await moonraker.setTemperature('heater_generic chamber', 45);
    await moonraker.setTemperature('temperature_fan exhaust', 40);
    await moonraker.setFanSpeed(0.5);
    expect(requests.map((r) => (body(r)! as Map)['script']), [
      'G28',
      'SET_HEATER_TEMPERATURE HEATER=extruder TARGET=215.0',
      'SET_HEATER_TEMPERATURE HEATER=chamber TARGET=45.0',
      'SET_TEMPERATURE_FAN_TARGET TEMPERATURE_FAN=exhaust TARGET=40.0',
      'M106 S128',
    ]);
  });

  test('rejects heater names that would inject G-code', () {
    final moonraker = client();
    expect(
      () => moonraker.setTemperature('extruder\nM112', 200),
      throwsArgumentError,
    );
    expect(() => moonraker.setTemperature('extruder', -5), throwsArgumentError);
    expect(
      () => moonraker.setTemperature('temperature_sensor raspberry_pi', 50),
      throwsArgumentError,
    );
    expect(() => moonraker.setFanSpeed(2), throwsArgumentError);
    expect(requests, isEmpty);
  });

  test('uploads into a folder and can start the print', () async {
    answer = (_) => {
      'item': {'path': 'parts/clip.gcode', 'root': 'gcodes'},
      'print_started': true,
      'action': 'create_file',
    };
    final file = await client().upload(
      'parts/clip.gcode',
      Uint8List.fromList(utf8.encode('G28\n')),
      startPrint: true,
    );
    expect(file.path, 'parts/clip.gcode');
    expect(file.group, 'parts');
    final request = requests.single;
    expect(request.url.path, '/server/files/upload');
    final multipart = latin1.decode(request.bodyBytes);
    expect(multipart, contains('name="root"'));
    expect(multipart, contains('name="path"\r\n\r\nparts'));
    expect(multipart, contains('name="print"\r\n\r\ntrue'));
    expect(multipart, contains('filename="clip.gcode"'));
  });

  test('streams an upload with progress', () async {
    answer = (_) => {
      'item': {'path': 'clip.gcode', 'root': 'gcodes'},
      'action': 'create_file',
    };
    final progress = <int>[];
    final file = await client().uploadStream(
      'clip.gcode',
      Stream.fromIterable([utf8.encode('G28\n'), utf8.encode('M84\n')]),
      length: 8,
      onProgress: (sent, total) {
        expect(total, 8);
        progress.add(sent);
      },
    );
    expect(file.path, 'clip.gcode');
    expect(file.size, 8);
    expect(progress, [4, 8]);
    final multipart = latin1.decode(requests.single.bodyBytes);
    expect(multipart, contains('filename="clip.gcode"'));
    expect(multipart, contains('G28\nM84\n'));
    expect(multipart, isNot(contains('name="print"')));
  });

  test('a cancelled stream upload fails as unreachable', () async {
    await expectLater(
      client().uploadStream(
        'clip.gcode',
        Stream.value(utf8.encode('G28\n')),
        length: 4,
        cancel: Future<void>.value(),
      ),
      throwsPrintServerException(PrintServerErrorKind.unreachable),
    );
  });

  test('lists enabled webcams with resolved URIs', () async {
    answer = (_) => {
      'result': {
        'webcams': [
          {
            'name': 'Bed cam',
            'enabled': true,
            'stream_url': '/webcam/?action=stream',
            'snapshot_url': '/webcam/?action=snapshot',
          },
          {'name': 'Off', 'enabled': false, 'stream_url': '/off'},
        ],
      },
    };
    final webcams = await client().webcams();
    expect(webcams.single.name, 'Bed cam');
    expect(
      webcams.single.streamUri,
      Uri.parse('http://printer.local:7125/webcam/?action=stream'),
    );
    expect(requests.single.url.path, '/server/webcams/list');
  });

  test('maps errors to PrintServerException', () async {
    final moonraker = MoonrakerClient(
      connection,
      PrintServerCredentials.none,
      httpClient: MockClient((_) async => http.Response('{}', 401)),
    );
    await expectLater(
      moonraker.pause(),
      throwsPrintServerException(PrintServerErrorKind.unauthorized),
    );
  });
}
