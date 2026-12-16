import 'dart:async';

import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:test/test.dart';

void main() {
  test('fanSpeedToPwm maps 0..1 to 0..255', () {
    expect(fanSpeedToPwm(0), 0);
    expect(fanSpeedToPwm(0.5), 128);
    expect(fanSpeedToPwm(1), 255);
    expect(() => fanSpeedToPwm(1.5), throwsArgumentError);
    expect(() => fanSpeedToPwm(double.nan), throwsArgumentError);
  });

  test('trackUploadProgress reports the bytes handed on', () async {
    final progress = <(int, int)>[];
    final tracked = trackUploadProgress(
      Stream.fromIterable([
        [1, 2],
        [3],
      ]),
      3,
      (sent, total) => progress.add((sent, total)),
    );
    expect(await tracked.toList(), [
      [1, 2],
      [3],
    ]);
    expect(progress, [(2, 3), (3, 3)]);
    const plain = Stream<List<int>>.empty();
    expect(trackUploadProgress(plain, 0, null), same(plain));
    expect(() => trackUploadProgress(plain, -1, null), throwsArgumentError);
  });

  test('readUploadContent reads at most length bytes', () async {
    final content = await readUploadContent(
      Stream.fromIterable([
        [1, 2],
        [3],
      ]),
      3,
    );
    expect(content, [1, 2, 3]);
    expect(readUploadContent(Stream.value([1, 2]), 1), throwsArgumentError);
  });

  test('cancelTokenFor cancels when the future completes', () async {
    expect(cancelTokenFor(null), isNull);
    final cancel = Completer<void>();
    final token = cancelTokenFor(cancel.future)!;
    expect(token.isCancelled, isFalse);
    cancel.complete();
    await token.whenCancelled;
    expect(token.isCancelled, isTrue);
  });

  test('parseAspectRatio reads W:H', () {
    expect(parseAspectRatio('16:9'), 16 / 9);
    expect(parseAspectRatio(' 4 : 3 '), 4 / 3);
    expect(parseAspectRatio('4:0'), isNull);
    expect(parseAspectRatio('wide'), isNull);
    expect(parseAspectRatio(1.5), isNull);
  });

  test('WebcamService groups MJPEG and WebRTC', () {
    expect(WebcamService.mjpegStreamerAdaptive.isMjpeg, isTrue);
    expect(WebcamService.webrtcGo2rtc.isWebrtc, isTrue);
    expect(WebcamService.hlsStream.isMjpeg, isFalse);
    expect(WebcamService.hlsStream.isWebrtc, isFalse);
    const webcam = Webcam(name: 'Cam');
    expect(webcam.service, WebcamService.unknown);
    expect(webcam.rotation, 0);
    expect(webcam.flipHorizontal, isFalse);
  });

  test('checkTargetTemperature rejects impossible values', () {
    checkTargetTemperature(0);
    checkTargetTemperature(260);
    expect(() => checkTargetTemperature(-1), throwsArgumentError);
    expect(() => checkTargetTemperature(900), throwsArgumentError);
  });

  test('resolveWebcamUri resolves relative URLs against the server', () {
    final base = Uri.parse('http://printer.local:7125/moonraker/');
    expect(
      resolveWebcamUri(base, '/webcam/?action=stream'),
      Uri.parse('http://printer.local:7125/webcam/?action=stream'),
    );
    expect(
      resolveWebcamUri(base, 'http://cam.local/stream'),
      Uri.parse('http://cam.local/stream'),
    );
    expect(resolveWebcamUri(base, ''), isNull);
    expect(resolveWebcamUri(base, null), isNull);
  });

  test('requireCapability throws unsupported', () {
    requireCapability({PrintServerCapability.control}, .control);
    expect(
      () => requireCapability(const {}, PrintServerCapability.webcam),
      throwsA(
        isA<PrintServerException>().having(
          (e) => e.kind,
          'kind',
          PrintServerErrorKind.unsupported,
        ),
      ),
    );
  });
}
