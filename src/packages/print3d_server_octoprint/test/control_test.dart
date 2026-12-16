import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_contract/print3d_server_contract.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_octoprint/print3d_server_octoprint.dart';
import 'package:test/test.dart';

void main() {
  final connection = ServerConnection(
    id: 'prusa',
    type: PrintServerType.octoprint,
    name: 'Prusa MK4',
    baseUri: Uri.parse('http://octopi.local/'),
  );
  late List<http.Request> requests;
  late Object? Function(http.Request request) answer;
  var status = 204;

  setUp(() {
    requests = [];
    answer = (_) => null;
    status = 204;
  });

  OctoPrintClient client() => OctoPrintClient(
    connection,
    const PrintServerCredentials(apiKey: 'fake-api-key'),
    httpClient: MockClient((request) async {
      requests.add(request);
      final json = answer(request);
      return http.Response(
        json == null ? '' : jsonEncode(json),
        json == null ? status : 200,
        headers: {'content-type': 'application/json'},
      );
    }),
  );

  String call(http.Request r) =>
      '${r.method} ${r.url.path} ${r.body.isEmpty ? '' : r.body}'.trim();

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

  test('controls jobs', () async {
    final octoprint = client();
    await octoprint.startPrint(
      const RemoteFile(path: 'parts/benchy.gcode', name: 'benchy.gcode'),
    );
    await octoprint.pause();
    await octoprint.resume();
    await octoprint.cancel();
    expect(requests.map(call), [
      'POST /api/files/local/parts/benchy.gcode {"command":"select","print":true}',
      'POST /api/job {"command":"pause","action":"pause"}',
      'POST /api/job {"command":"pause","action":"resume"}',
      'POST /api/job {"command":"cancel"}',
    ]);
    expect(requests.first.headers['x-api-key'], 'fake-api-key');
  });

  test('sends G-code lines, temperatures and fan speed', () async {
    final octoprint = client();
    await octoprint.sendGcode('G28\n\nG1 Z10\n');
    await octoprint.setTemperature('tool1', 210);
    await octoprint.setTemperature('bed', 60);
    await octoprint.setTemperature('chamber', 40);
    await octoprint.setFanSpeed(1);
    expect(requests.map(call), [
      'POST /api/printer/command {"commands":["G28","G1 Z10"]}',
      'POST /api/printer/tool {"command":"target","targets":{"tool1":210.0}}',
      'POST /api/printer/bed {"command":"target","target":60.0}',
      'POST /api/printer/chamber {"command":"target","target":40.0}',
      'POST /api/printer/command {"commands":["M106 S255"]}',
    ]);
  });

  test('rejects unknown heaters', () {
    expect(() => client().setTemperature('extruder', 200), throwsArgumentError);
    expect(requests, isEmpty);
  });

  test('uploads a file and reads the stored path', () async {
    answer = (_) => {
      'done': true,
      'files': {
        'local': {'name': 'clip.gcode', 'path': 'parts/clip.gcode'},
      },
    };
    final file = await client().upload(
      'parts/clip.gcode',
      Uint8List.fromList(utf8.encode('G28\n')),
      startPrint: true,
    );
    expect(file.path, 'parts/clip.gcode');
    final multipart = latin1.decode(requests.single.bodyBytes);
    expect(requests.single.url.path, '/api/files/local');
    expect(multipart, contains('name="path"\r\n\r\nparts'));
    expect(multipart, contains('name="print"\r\n\r\ntrue'));
    expect(multipart, contains('filename="clip.gcode"'));
  });

  test('streams an upload with progress', () async {
    answer = (_) => {
      'done': true,
      'files': {
        'local': {'name': 'clip.gcode', 'path': 'clip.gcode'},
      },
    };
    final progress = <int>[];
    final file = await client().uploadStream(
      'clip.gcode',
      Stream.value(utf8.encode('G28\n')),
      length: 4,
      onProgress: (sent, _) => progress.add(sent),
    );
    expect(file.path, 'clip.gcode');
    expect(file.size, 4);
    expect(progress, [4]);
    final multipart = latin1.decode(requests.single.bodyBytes);
    expect(multipart, contains('filename="clip.gcode"'));
    expect(multipart, contains('G28\n'));
  });

  test('reads the webcam from the settings', () async {
    answer = (_) => {
      'webcam': {
        'webcamEnabled': true,
        'streamUrl': '/webcam/?action=stream',
        'snapshotUrl': 'http://127.0.0.1:8080/?action=snapshot',
      },
    };
    final webcam = (await client().webcams()).single;
    expect(
      webcam.streamUri,
      Uri.parse('http://octopi.local/webcam/?action=stream'),
    );
    expect(
      webcam.snapshotUri,
      Uri.parse('http://127.0.0.1:8080/?action=snapshot'),
    );
    expect(webcam.rotation, 0);
    expect(webcam.flipHorizontal, isFalse);

    answer = (_) => {
      'webcam': {
        'streamUrl': '/webcam/?action=stream',
        'flipH': true,
        'flipV': true,
        'rotate90': true,
        'streamRatio': '16:9',
      },
    };
    final turned = (await client().webcams()).single;
    expect(turned.rotation, 270);
    expect(turned.flipHorizontal, isTrue);
    expect(turned.flipVertical, isTrue);
    expect(turned.aspectRatio, 16 / 9);

    answer = (_) => {
      'webcam': {'webcamEnabled': false, 'streamUrl': '/webcam/'},
    };
    expect(await client().webcams(), isEmpty);
  });

  test('maps a conflict (printer not operational) to an exception', () async {
    status = 409;
    await expectLater(
      client().pause(),
      throwsPrintServerException(PrintServerErrorKind.conflict),
    );
  });
}
