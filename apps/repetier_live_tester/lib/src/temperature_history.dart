import 'package:print3d_server_core/print3d_server_core.dart';

final class TemperatureSample {
  const TemperatureSample({required this.timestamp, required this.actual});

  final DateTime timestamp;
  final double actual;
}

final class TemperatureHistory {
  static const window = Duration(minutes: 5);

  final Map<String, List<TemperatureSample>> _samples = {};

  void record(DateTime timestamp, Iterable<Temperature> temperatures) {
    for (final temperature in temperatures) {
      if (!temperature.actual.isFinite) continue;
      _samples
          .putIfAbsent(temperature.sensor, () => [])
          .add(
            TemperatureSample(timestamp: timestamp, actual: temperature.actual),
          );
    }
    _prune(timestamp.subtract(window));
  }

  Map<String, List<TemperatureSample>> snapshot(DateTime now) {
    _prune(now.subtract(window));
    return Map.unmodifiable({
      for (final entry in _samples.entries)
        entry.key: List<TemperatureSample>.unmodifiable(entry.value),
    });
  }

  void clear() => _samples.clear();

  void _prune(DateTime cutoff) {
    for (final entry in _samples.entries.toList()) {
      entry.value.removeWhere((sample) => sample.timestamp.isBefore(cutoff));
      if (entry.value.isEmpty) _samples.remove(entry.key);
    }
  }
}
