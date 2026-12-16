double? _double(Object? value) => value is num ? value.toDouble() : null;

int? _int(Object? value) => value is num ? value.toInt() : null;

Map<String, dynamic> _map(Object? value) =>
    value is Map<String, dynamic> ? value : const {};

/// State of a system service (systemd unit) on the Moonraker host.
final class MoonrakerServiceState {
  /// Creates a state.
  const new({required this.activeState, required this.subState});

  /// Parses a unit status (`active_state`, `sub_state`).
  factory fromJson(Map<String, dynamic> json) => MoonrakerServiceState(
    activeState: json['active_state'] as String? ?? 'unknown',
    subState: json['sub_state'] as String? ?? 'unknown',
  );

  /// systemd active state, for example `active`, `inactive` or `failed`.
  final String activeState;

  /// systemd sub state, for example `running` or `dead`.
  final String subState;

  /// Whether the service is running.
  bool get isActive => activeState == 'active';

  @override
  String toString() => 'MoonrakerServiceState($activeState, $subState)';
}

/// Host information of `machine/system_info`.
final class MoonrakerSystemInfo {
  /// Creates system information.
  const new({
    this.model,
    this.cpuDescription,
    this.cpuCount,
    this.totalMemoryKb,
    this.distribution,
    this.services = const [],
    this.serviceStates = const {},
    this.virtualization,
  });

  /// Parses the `system_info` object.
  factory fromJson(Map<String, dynamic> json) {
    final cpu = _map(json['cpu_info']);
    final distribution = _map(json['distribution']);
    final virt = _map(json['virtualization'])['virt_type'];
    return MoonrakerSystemInfo(
      model: _text(cpu['model']),
      cpuDescription: _text(cpu['cpu_desc']),
      cpuCount: _int(cpu['cpu_count']),
      totalMemoryKb: _int(cpu['total_memory']),
      distribution: _text(distribution['name']),
      services: List.unmodifiable([
        for (final s in json['available_services'] as List<dynamic>? ?? [])
          '$s',
      ]),
      serviceStates: Map.unmodifiable({
        for (final MapEntry(:key, :value) in _map(
          json['service_state'],
        ).entries)
          if (value is Map<String, dynamic>)
            key: MoonrakerServiceState.fromJson(value),
      }),
      virtualization: virt is String && virt != 'none' ? virt : null,
    );
  }

  static String? _text(Object? value) =>
      value is String && value.isNotEmpty ? value : null;

  /// Board model, for example `Raspberry Pi 4 Model B Rev 1.4`.
  final String? model;

  /// CPU description.
  final String? cpuDescription;

  /// Number of CPU cores.
  final int? cpuCount;

  /// Total memory in kB.
  final int? totalMemoryKb;

  /// Operating system, for example `Debian GNU/Linux 12 (bookworm)`.
  final String? distribution;

  /// Services Moonraker may start, stop and restart.
  final List<String> services;

  /// State of the [services].
  final Map<String, MoonrakerServiceState> serviceStates;

  /// Virtualization or container type, `null` on bare metal.
  final String? virtualization;
}

/// Traffic of a network interface.
final class MoonrakerNetworkUsage {
  /// Creates network usage.
  const new({this.rxBytes, this.txBytes, this.bandwidth});

  /// Bytes received since the interface came up.
  final int? rxBytes;

  /// Bytes sent since the interface came up.
  final int? txBytes;

  /// Current bandwidth in bytes per second.
  final double? bandwidth;
}

/// Load of the Moonraker host (`machine/proc_stats` and
/// `notify_proc_stat_update`).
final class MoonrakerProcStats {
  /// Creates process statistics.
  const new({
    this.cpuTemperature,
    this.cpuUsage,
    this.moonrakerCpuUsage,
    this.moonrakerMemoryKb,
    this.memoryTotalKb,
    this.memoryUsedKb,
    this.memoryAvailableKb,
    this.uptime,
    this.websocketConnections,
    this.throttledFlags = const [],
    this.network = const {},
  });

  /// Parses `machine/proc_stats` (where `moonraker_stats` is a list of
  /// samples) or a `notify_proc_stat_update` (a single sample).
  factory fromJson(Map<String, dynamic> json) {
    final samples = json['moonraker_stats'];
    final latest = samples is List
        ? _map(samples.isEmpty ? null : samples.last)
        : _map(samples);
    final memory = _map(json['system_memory']);
    final uptime = _double(json['system_uptime']);
    return MoonrakerProcStats(
      cpuTemperature: _double(json['cpu_temp']),
      cpuUsage: _double(_map(json['system_cpu_usage'])['cpu']),
      moonrakerCpuUsage: _double(latest['cpu_usage']),
      moonrakerMemoryKb: _int(latest['memory']),
      memoryTotalKb: _int(memory['total']),
      memoryUsedKb: _int(memory['used']),
      memoryAvailableKb: _int(memory['available']),
      uptime: uptime == null
          ? null
          : Duration(milliseconds: (uptime * 1000).round()),
      websocketConnections: _int(json['websocket_connections']),
      throttledFlags: List.unmodifiable([
        for (final f
            in _map(json['throttled_state'])['flags'] as List<dynamic>? ?? [])
          '$f',
      ]),
      network: Map.unmodifiable({
        for (final MapEntry(:key, :value) in _map(json['network']).entries)
          if (value is Map<String, dynamic>)
            key: MoonrakerNetworkUsage(
              rxBytes: _int(value['rx_bytes']),
              txBytes: _int(value['tx_bytes']),
              bandwidth: _double(value['bandwidth']),
            ),
      }),
    );
  }

  /// CPU temperature in °C, if available.
  final double? cpuTemperature;

  /// Overall CPU usage in percent (0 to 100).
  final double? cpuUsage;

  /// CPU usage of the Moonraker process in percent.
  final double? moonrakerCpuUsage;

  /// Memory of the Moonraker process in kB.
  final int? moonrakerMemoryKb;

  /// Total memory of the host in kB.
  final int? memoryTotalKb;

  /// Used memory of the host in kB.
  final int? memoryUsedKb;

  /// Available memory of the host in kB.
  final int? memoryAvailableKb;

  /// Time since the host booted.
  final Duration? uptime;

  /// Open WebSocket connections to Moonraker.
  final int? websocketConnections;

  /// Raspberry Pi throttling flags, for example `Under-Voltage Detected`.
  final List<String> throttledFlags;

  /// Traffic per network interface.
  final Map<String, MoonrakerNetworkUsage> network;
}

/// Recent readings of one sensor from `server/temperature_store`, oldest
/// first, one per second.
final class MoonrakerTemperatureHistory {
  /// Creates a history.
  const new({
    required this.temperatures,
    this.targets,
    this.powers,
    this.speeds,
  });

  /// Parses a sensor object.
  factory fromJson(Map<String, dynamic> json) => MoonrakerTemperatureHistory(
    temperatures: List.unmodifiable([
      for (final t in json['temperatures'] as List<dynamic>? ?? []) _double(t),
    ]),
    targets: _doubles(json['targets']),
    powers: _doubles(json['powers']),
    speeds: _doubles(json['speeds']),
  );

  static List<double>? _doubles(Object? value) => value is List
      ? List.unmodifiable([for (final v in value) _double(v) ?? 0])
      : null;

  /// Temperatures in °C; `null` where a monitor recorded nothing.
  final List<double?> temperatures;

  /// Targets in °C, for heaters.
  final List<double>? targets;

  /// Heater power from 0 to 1.
  final List<double>? powers;

  /// Fan speed from 0 to 1, for temperature fans.
  final List<double>? speeds;
}
