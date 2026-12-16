import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_contract/print3d_server_contract.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_prusalink/print3d_server_prusalink.dart';
import 'package:test/test.dart';

void main() {
  final connection = ServerConnection(
    id: 'mk4',
    type: PrintServerType.prusaLink,
    name: 'MK4',
    baseUri: Uri.parse('http://printer.local'),
  );
  late List<http.Request> requests;
  late http.Response Function(http.Request request) answer;

  http.Response json(Object body) => http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json'},
  );

  setUp(() {
    requests = [];
    answer = (request) => switch (request.url.path) {
      '/api/v1/status' => json({
        'printer': {'state': 'PRINTING'},
        'job': {'id': 342, 'progress': 10},
      }),
      '/api/v1/storage' => json({
        'storage_list': [
          {
            'path': '/local',
            'type': 'LOCAL',
            'read_only': true,
            'available': true,
          },
          {
            'path': '/usb/',
            'type': 'USB',
            'read_only': false,
            'available': true,
          },
        ],
      }),
      _ => http.Response('', 204),
    };
  });

  PrusaLinkClient client() => PrusaLinkClient(
    connection,
    PrintServerCredentials.none,
    httpClient: MockClient((request) async {
      requests.add(request);
      return answer(request);
    }),
  );

  String sent(http.Request r) => '${r.method} ${r.url.path}';

  test('is a PrintServerControl with control and webcam', () {
    expect(
      client().capabilities,
      containsAll([
        PrintServerCapability.control,
        PrintServerCapability.webcam,
      ]),
    );
  });

  test('starts, pauses, resumes and cancels the running job', () async {
    final prusa = client();
    await prusa.startPrint(
      const RemoteFile(path: 'usb/PARTS/BRACKE~1.BGC', name: 'bracket'),
    );
    await prusa.pause();
    await prusa.resume();
    await prusa.cancel();
    expect(requests.map(sent), [
      'POST /api/v1/files/usb/PARTS/BRACKE~1.BGC',
      'GET /api/v1/status',
      'PUT /api/v1/job/342/pause',
      'GET /api/v1/status',
      'PUT /api/v1/job/342/resume',
      'GET /api/v1/status',
      'DELETE /api/v1/job/342',
    ]);
  });

  test('pause without a job is a conflict', () async {
    answer = (_) => json({
      'printer': {'state': 'IDLE'},
    });
    await expectLater(
      client().pause(),
      throwsPrintServerException(PrintServerErrorKind.conflict),
    );
  });

  test('uploads to the first writable storage and starts', () async {
    final file = await client().upload(
      'parts/new part.bgcode',
      Uint8List.fromList([1, 2, 3]),
      startPrint: true,
    );
    final put = requests.last;
    expect(sent(put), 'PUT /api/v1/files/usb/parts/new%20part.bgcode');
    expect(put.headers['print-after-upload'], '?1');
    expect(put.headers['overwrite'], '?1');
    expect(put.bodyBytes, [1, 2, 3]);
    expect(file.path, 'usb/parts/new part.bgcode');
    expect(file.group, 'parts');
  });

  test('upload keeps an explicit writable storage', () async {
    await client().upload('usb/a.gcode', Uint8List(1));
    expect(sent(requests.last), 'PUT /api/v1/files/usb/a.gcode');
    expect(requests.last.headers['print-after-upload'], '?0');
  });

  test('stream upload reads the content and puts it', () async {
    final progress = <int>[];
    await client().uploadStream(
      'usb/a.gcode',
      Stream.fromIterable([
        [1, 2],
        [3],
      ]),
      length: 3,
      onProgress: (sent, _) => progress.add(sent),
    );
    expect(sent(requests.last), 'PUT /api/v1/files/usb/a.gcode');
    expect(requests.last.bodyBytes, [1, 2, 3]);
    expect(progress, [2, 3]);
  });

  test('stream upload rejects content longer than length', () async {
    await expectLater(
      client().uploadStream('usb/a.gcode', Stream.value([1, 2]), length: 1),
      throwsArgumentError,
    );
  });

  test('G-code, temperature and fan are unsupported', () async {
    final prusa = client();
    for (final call in [
      () => prusa.sendGcode('G28'),
      () => prusa.setTemperature('nozzle', 200),
      () => prusa.setFanSpeed(0.5),
    ]) {
      await expectLater(
        call(),
        throwsPrintServerException(PrintServerErrorKind.unsupported),
      );
    }
    expect(requests, isEmpty);
  });

  test('snapshot loads the camera image, null without image', () async {
    answer = (request) => request.url.path.endsWith('/c1/snap')
        ? http.Response.bytes([0x89, 0x50], 200)
        : http.Response('', 204);
    final prusa = client();
    final webcam = Webcam(
      name: 'c1',
      snapshotUri: Uri.parse('http://printer.local/api/v1/cameras/c1/snap'),
    );
    expect(await prusa.snapshot(webcam), [0x89, 0x50]);
    expect(await prusa.snapshot(), isNull);
    expect(sent(requests.last), 'GET /api/v1/cameras/snap');
  });
}
