import 'package:flutter_test/flutter_test.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:repetier_live_tester/src/temperature_history.dart';

void main() {
  test('keeps only the rolling five-minute window per sensor', () {
    final history = TemperatureHistory();
    final start = DateTime.utc(2025, 1, 1);
    history.record(start, [const Temperature(sensor: 'extruder', actual: 20)]);
    history.record(start.add(const Duration(minutes: 1)), [
      const Temperature(sensor: 'bed', actual: 30),
    ]);
    final latest = start.add(const Duration(minutes: 6, seconds: 2));
    history.record(latest, [const Temperature(sensor: 'extruder', actual: 25)]);

    final samples = history.snapshot(latest);
    expect(samples.keys, ['extruder']);
    expect(samples['extruder']!.map((sample) => sample.actual), [25]);
  });

  test('returns an immutable snapshot', () {
    final history = TemperatureHistory();
    final now = DateTime.utc(2025, 1, 1);
    history.record(now, [const Temperature(sensor: 'extruder', actual: 20)]);

    expect(
      () => history.snapshot(now)['extruder']!.clear(),
      throwsUnsupportedError,
    );
  });
}
