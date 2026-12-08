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
