import 'dart:convert';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    show ReconnectPolicy;
import 'package:ar_rest_api_client/testing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_moonraker/print3d_server_moonraker.dart';
import 'package:print3d_server_moonraker/src/moonraker_parsing.dart';
import 'package:test/test.dart';

/// Webcam entry shaped after the Moonraker documentation
/// (docs/external_api/webcams.md), not recorded from a device.
Map<String, dynamic> _entry({
  String name = 'Bed cam',
  String service = 'webrtc-camerastreamer',
  bool enabled = true,
}) => {
  'name': name,
  'location': 'printer',
  'service': service,
  'enabled': enabled,
  'icon': 'mdiWebcam',
  'target_fps': 20,
  'target_fps_idle': 5,
  'stream_url': '/webcam/webrtc',
  'snapshot_url': '/webcam/?action=snapshot',
  'flip_horizontal': true,
  'flip_vertical': false,
  'rotation': 90,
  'aspect_ratio': '16:9',
  'extra_data': <String, dynamic>{},
  'source': 'database',
  'uid': '341778f9-387f-455b-8b69-ff68442d41d9',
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

  void expectBedCam(Webcam cam) {
    expect(cam.name, 'Bed cam');
    expect(cam.id, '341778f9-387f-455b-8b69-ff68442d41d9');
    expect(cam.service, WebcamService.webrtcCameraStreamer);
    expect(cam.service.isWebrtc, isTrue);
    expect(cam.streamUri, Uri.parse('http://printer.local/webcam/webrtc'));
    expect(
      cam.snapshotUri,
      Uri.parse('http://printer.local/webcam/?action=snapshot'),
    );
    expect(cam.rotation, 90);
    expect(cam.flipHorizontal, isTrue);
    expect(cam.flipVertical, isFalse);
    expect(cam.targetFps, 20);
    expect(cam.aspectRatio, 16 / 9);
  }

  test('lists webcams with all display settings', () async {
    answer = (_) => {
      'result': {
        'webcams': [_entry(), _entry(name: 'Off', enabled: false)],
      },
    };
    final webcams = await client().webcams();
    expectBedCam(webcams.single);
  });

  test('maps every Moonraker service', () async {
    const services = {
      'mjpegstreamer': WebcamService.mjpegStreamer,
      'mjpegstreamer-adaptive': WebcamService.mjpegStreamerAdaptive,
      'uv4l-mjpeg': WebcamService.uv4lMjpeg,
      'ipstream': WebcamService.ipStream,
      'webrtc-camerastreamer': WebcamService.webrtcCameraStreamer,
      'webrtc-go2rtc': WebcamService.webrtcGo2rtc,
      'webrtc-mediamtx': WebcamService.webrtcMediaMtx,
      'webrtc-janus': WebcamService.webrtcJanus,
      'hlsstream': WebcamService.hlsStream,
      'jmuxer-stream': WebcamService.jmuxerStream,
      'iframe': WebcamService.iframe,
      'something-new': WebcamService.unknown,
    };
    answer = (_) => {
      'result': {
        'webcams': [
          for (final service in services.keys) _entry(service: service),
          {'name': 'Old', 'stream_url': '/webcam/'},
        ],
      },
    };
    final webcams = await client().webcams();
    expect(webcams.map((w) => w.service), [
      ...services.values,
      WebcamService.unknown,
    ]);
    final old = webcams.last;
    expect(old.rotation, 0);
    expect(old.flipHorizontal, isFalse);
    expect(old.targetFps, isNull);
    expect(old.aspectRatio, isNull);
  });

  test('relative addresses refer to the web server, not to Moonraker', () {
    String stream(String base, String address) => MoonrakerParsing.webcam({
      'stream_url': address,
    }, Uri.parse(base)).streamUri.toString();
    const relative = '/webcam/?action=stream';

    expect(
      stream('http://printer.local:7125', relative),
      'http://printer.local/webcam/?action=stream',
    );
    expect(
      stream('https://printer.local:7130', relative),
      'https://printer.local/webcam/?action=stream',
    );
    // A reverse proxy serves both.
    expect(
      stream('https://printer.example:8443', relative),
      'https://printer.example:8443/webcam/?action=stream',
    );
    expect(
      stream('http://printer.local:7125', 'http://printer.local:8080/?x=1'),
      'http://printer.local:8080/?x=1',
    );
  });

  test('ignores invalid rotation and aspect ratio', () async {
    answer = (_) => {
      'result': {
        'webcams': [
          {..._entry(), 'rotation': 45, 'aspect_ratio': 'wide'},
        ],
      },
    };
    final cam = (await client().webcams()).single;
    expect(cam.rotation, 0);
    expect(cam.aspectRatio, isNull);
  });

  test('reads one webcam by id, also when disabled', () async {
    answer = (_) => {
      'result': {'webcam': _entry(enabled: false)},
    };
    expectBedCam(await client().webcam('341778f9-387f-455b-8b69-ff68442d41d9'));
    final request = requests.single;
    expect(request.method, 'GET');
    expect(request.url.path, '/server/webcams/item');
    expect(request.url.queryParameters, {
      'uid': '341778f9-387f-455b-8b69-ff68442d41d9',
    });
  });

  test('tests a webcam', () async {
    answer = (_) => {
      'result': {
        'name': 'Bed cam',
        'snapshot_reachable': true,
        'snapshot_url': 'http://127.0.0.1:80/webcam/?action=snapshot',
        'stream_url': 'http://127.0.0.1:80/webcam/?action=stream',
      },
    };
    final result = await client().testWebcam('uid-1');
    expect(result.name, 'Bed cam');
    expect(result.snapshotReachable, isTrue);
    expect(
      result.snapshotUri,
      Uri.parse('http://127.0.0.1:80/webcam/?action=snapshot'),
    );
    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '/server/webcams/test');
    expect(requests.single.url.queryParameters, {'uid': 'uid-1'});
  });

  test('a missing webcam fails as not found', () async {
    final moonraker = MoonrakerClient(
      connection,
      PrintServerCredentials.none,
      httpClient: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'error': {'code': 404, 'message': 'Webcam not found'},
          }),
          404,
          headers: {'content-type': 'application/json'},
        ),
      ),
    );
    await expectLater(
      moonraker.webcam('nope'),
      throwsA(
        isA<PrintServerException>().having(
          (e) => e.kind,
          'kind',
          PrintServerErrorKind.notFound,
        ),
      ),
    );
  });

  test('reports webcam changes of a session', () async {
    final moonraker = client();
    final session = moonraker.session(
      reconnect: ReconnectPolicy(baseDelay: Duration.zero, jitter: 0),
    );
    final changes = moonraker.webcamChanges(session);
    final first = changes.first;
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
    socket
      ..push({
        'jsonrpc': '2.0',
        'method': 'notify_gcode_response',
        'params': ['ok'],
      })
      ..push({
        'jsonrpc': '2.0',
        'method': 'notify_webcams_changed',
        'params': [
          {
            'webcams': [_entry()],
          },
        ],
      });
    expectBedCam((await first).single);
    await session.close();
  });
}
