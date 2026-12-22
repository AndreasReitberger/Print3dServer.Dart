/// The printer objects Klipper offers (`printer.objects.list`), grouped by
/// kind.
///
/// Object names are Klipper's, for example `extruder1`,
/// `heater_generic chamber` or `gcode_macro PRINT_START`. Use
/// [displayName] for the part a user sees.
final class KlipperObjects {
  /// Groups [names] as returned by `printer.objects.list`.
  factory(Iterable<String> names) {
    final all = List<String>.unmodifiable(names);
    List<String> where(bool Function(String type) test) =>
        List.unmodifiable(all.where((n) => test(_type(n))));
    return KlipperObjects._(
      all: all,
      extruders: where(_extruder.hasMatch),
      heaterBed: all.contains('heater_bed') ? 'heater_bed' : null,
      genericHeaters: where((t) => t == 'heater_generic'),
      temperatureSensors: where((t) => t == 'temperature_sensor'),
      temperatureFans: where((t) => t == 'temperature_fan'),
      fans: where(_fanTypes.contains),
      filamentSensors: where(
        (t) => t == 'filament_switch_sensor' || t == 'filament_motion_sensor',
      ),
      outputPins: where((t) => t == 'output_pin'),
      macros: List.unmodifiable([
        for (final n in all)
          if (_type(n) == 'gcode_macro') displayName(n),
      ]),
    );
  }

  new _({
    required this.all,
    required this.extruders,
    required this.heaterBed,
    required this.genericHeaters,
    required this.temperatureSensors,
    required this.temperatureFans,
    required this.fans,
    required this.filamentSensors,
    required this.outputPins,
    required this.macros,
  });

  /// Objects every Moonraker connection reads when Klipper offers them.
  static const statusObjects = [
    'webhooks',
    'print_stats',
    'display_status',
    'virtual_sdcard',
    'idle_timeout',
    'toolhead',
    'gcode_move',
  ];

  static final _extruder = RegExp(r'^extruder\d*$');

  static const _fanTypes = {
    'fan',
    'fan_generic',
    'heater_fan',
    'controller_fan',
  };

  /// All object names.
  final List<String> all;

  /// `extruder`, `extruder1`, ... in Klipper's order.
  final List<String> extruders;

  /// `heater_bed`, if configured.
  final String? heaterBed;

  /// `heater_generic <name>` objects.
  final List<String> genericHeaters;

  /// `temperature_sensor <name>` objects.
  final List<String> temperatureSensors;

  /// `temperature_fan <name>` objects.
  final List<String> temperatureFans;

  /// `fan` (part cooling fan), `fan_generic`, `heater_fan` and
  /// `controller_fan` objects.
  final List<String> fans;

  /// `filament_switch_sensor` and `filament_motion_sensor` objects.
  final List<String> filamentSensors;

  /// `output_pin <name>` objects.
  final List<String> outputPins;

  /// Names of the G-code macros (`gcode_macro <name>`), including hidden
  /// ones whose name starts with `_`.
  final List<String> macros;

  /// Objects with a temperature: heaters, sensors and temperature fans.
  List<String> get temperatureObjects => [
    ...extruders,
    ?heaterBed,
    ...genericHeaters,
    ...temperatureFans,
    ...temperatureSensors,
  ];

  /// Whether Klipper offers [name].
  bool contains(String name) => all.contains(name);

  /// The objects for a subscription or query: [statusObjects] that exist,
  /// temperatures, fans and filament sensors (all fields).
  Map<String, List<String>?> subscription() => {
    for (final o in statusObjects)
      if (contains(o)) o: null,
    for (final o in temperatureObjects) o: null,
    for (final o in fans) o: null,
    for (final o in filamentSensors) o: null,
  };

  /// The part of an object name a user sees: `chamber` for
  /// `heater_generic chamber`, the name itself for `extruder`.
  static String displayName(String object) {
    final space = object.indexOf(' ');
    return space < 0 ? object : object.substring(space + 1).trim();
  }

  /// The object type: `heater_generic` for `heater_generic chamber`.
  static String typeOf(String object) => _type(object);

  static String _type(String object) {
    final space = object.indexOf(' ');
    return space < 0 ? object : object.substring(0, space);
  }
}

/// Kind of a [KlipperHeater].
enum KlipperHeaterKind {
  /// `extruder`, `extruder1`, ...
  extruder,

  /// `heater_bed`.
  bed,

  /// `heater_generic <name>`.
  generic,

  /// `temperature_fan <name>`: a fan that holds a target temperature.
  temperatureFan,
}

/// A heater (or temperature fan) with its current values.
final class KlipperHeater {
  /// Creates a heater.
  const new({
    required this.object,
    required this.kind,
    this.temperature,
    this.target,
    this.power,
    this.canExtrude,
  });

  /// Klipper object name, for example `heater_generic chamber`.
  final String object;

  /// Kind of heater.
  final KlipperHeaterKind kind;

  /// Current temperature in °C.
  final double? temperature;

  /// Target temperature in °C (0 is off).
  final double? target;

  /// Heater duty cycle from 0 to 1 (fan speed for temperature fans).
  final double? power;

  /// Whether the extruder is hot enough to extrude (`can_extrude`, at or
  /// above `min_extrude_temp`); `null` for other heaters.
  final bool? canExtrude;

  /// Name a user sees.
  String get name => KlipperObjects.displayName(object);
}

/// A temperature sensor without a heater (`temperature_sensor <name>`).
final class KlipperTemperatureSensor {
  /// Creates a sensor.
  const new({
    required this.object,
    this.temperature,
    this.measuredMin,
    this.measuredMax,
  });

  /// Klipper object name.
  final String object;

  /// Current temperature in °C.
  final double? temperature;

  /// Lowest reading since Klipper started.
  final double? measuredMin;

  /// Highest reading since Klipper started.
  final double? measuredMax;

  /// Name a user sees.
  String get name => KlipperObjects.displayName(object);
}

/// A fan with its current speed.
final class KlipperFan {
  /// Creates a fan.
  const new({required this.object, this.speed, this.rpm});

  /// Klipper object name: `fan` is the part cooling fan.
  final String object;

  /// Speed from 0 to 1.
  final double? speed;

  /// Revolutions per minute, if a tachometer is configured.
  final int? rpm;

  /// Object type: `fan`, `fan_generic`, `heater_fan`, `controller_fan` or
  /// `temperature_fan`.
  String get type => KlipperObjects.typeOf(object);

  /// Name a user sees.
  String get name => KlipperObjects.displayName(object);

  /// Whether the speed can be set with `SET_FAN_SPEED` (`fan_generic`)
  /// or `M106` (`fan`); other fans are controlled by Klipper.
  bool get isControllable => type == 'fan' || type == 'fan_generic';
}

/// A filament runout sensor.
final class KlipperFilamentSensor {
  /// Creates a sensor.
  const new({required this.object, this.enabled, this.filamentDetected});

  /// Klipper object name.
  final String object;

  /// Whether the sensor is enabled.
  final bool? enabled;

  /// Whether filament is detected.
  final bool? filamentDetected;

  /// Name a user sees.
  String get name => KlipperObjects.displayName(object);
}

/// The `toolhead` object.
final class KlipperToolhead {
  /// Creates toolhead values.
  const new({
    this.homedAxes = '',
    this.position,
    this.axisMinimum,
    this.axisMaximum,
    this.activeExtruder,
    this.maxVelocity,
    this.maxAccel,
  });

  /// Homed axes, for example `xyz`; empty if none.
  final String homedAxes;

  /// Commanded position `[x, y, z, e]`.
  final List<double>? position;

  /// Minimum valid position `[x, y, z, e]`.
  final List<double>? axisMinimum;

  /// Maximum valid position `[x, y, z, e]`.
  final List<double>? axisMaximum;

  /// Object name of the selected extruder.
  final String? activeExtruder;

  /// Current velocity limit in mm/s.
  final double? maxVelocity;

  /// Current acceleration limit in mm/s².
  final double? maxAccel;

  /// Whether [axes] (for example `xy`) are all homed.
  bool isHomed(String axes) =>
      axes.toLowerCase().split('').every(homedAxes.toLowerCase().contains);
}

/// Printer state from Klipper's objects, as far as they were subscribed or
/// queried. Missing objects leave their fields `null` or empty.
final class KlipperStatus {
  /// Reads merged object state, for example `MoonrakerStatus.objects` or the
  /// `status` of `printer.objects.query`.
  factory fromObjects(Map<String, Map<String, dynamic>> objects) {
    Map<String, dynamic> get(String name) => objects[name] ?? const {};
    final stats = get('print_stats');
    final info = stats['info'] is Map<String, dynamic>
        ? stats['info'] as Map<String, dynamic>
        : const <String, dynamic>{};
    final display = get('display_status');
    final sdcard = get('virtual_sdcard');
    final gcodeMove = get('gcode_move');
    final webhooks = get('webhooks');
    final toolhead = objects['toolhead'];
    final heaters = <KlipperHeater>[];
    final sensors = <KlipperTemperatureSensor>[];
    final fans = <KlipperFan>[];
    final filamentSensors = <KlipperFilamentSensor>[];

    for (final MapEntry(key: name, :value) in objects.entries) {
      final type = KlipperObjects.typeOf(name);
      final kind = switch (type) {
        'heater_bed' => KlipperHeaterKind.bed,
        'heater_generic' => KlipperHeaterKind.generic,
        'temperature_fan' => KlipperHeaterKind.temperatureFan,
        _ when KlipperObjects._extruder.hasMatch(type) =>
          KlipperHeaterKind.extruder,
        _ => null,
      };
      if (kind != null) {
        heaters.add(
          KlipperHeater(
            object: name,
            kind: kind,
            temperature: _double(value['temperature']),
            target: _double(value['target']),
            power: _double(value['power'] ?? value['speed']),
            canExtrude: kind == KlipperHeaterKind.extruder
                ? value['can_extrude'] as bool?
                : null,
          ),
        );
      }
      if (type == 'temperature_sensor') {
        sensors.add(
          KlipperTemperatureSensor(
            object: name,
            temperature: _double(value['temperature']),
            measuredMin: _double(value['measured_min_temp']),
            measuredMax: _double(value['measured_max_temp']),
          ),
        );
      }
      if (KlipperObjects._fanTypes.contains(type) ||
          type == 'temperature_fan') {
        fans.add(
          KlipperFan(
            object: name,
            speed: _double(value['speed']),
            rpm: (value['rpm'] as num?)?.toInt(),
          ),
        );
      }
      if (type == 'filament_switch_sensor' ||
          type == 'filament_motion_sensor') {
        filamentSensors.add(
          KlipperFilamentSensor(
            object: name,
            enabled: value['enabled'] as bool?,
            filamentDetected: value['filament_detected'] as bool?,
          ),
        );
      }
    }

    return KlipperStatus._(
      klippyState: webhooks['state'] as String?,
      klippyMessage: _text(webhooks['state_message']),
      printState: stats['state'] as String?,
      fileName: _text(stats['filename']),
      printDuration: _seconds(stats['print_duration']),
      totalDuration: _seconds(stats['total_duration']),
      filamentUsedMm: _double(stats['filament_used']),
      message: _text(stats['message']),
      currentLayer: (info['current_layer'] as num?)?.toInt(),
      totalLayers: (info['total_layer'] as num?)?.toInt(),
      progress: _double(display['progress'] ?? sdcard['progress']),
      displayMessage: _text(display['message']),
      idleState: get('idle_timeout')['state'] as String?,
      speedFactor: _double(gcodeMove['speed_factor']),
      extrudeFactor: _double(gcodeMove['extrude_factor']),
      toolhead: toolhead == null
          ? null
          : KlipperToolhead(
              homedAxes: toolhead['homed_axes'] as String? ?? '',
              position: _doubles(toolhead['position']),
              axisMinimum: _doubles(toolhead['axis_minimum']),
              axisMaximum: _doubles(toolhead['axis_maximum']),
              activeExtruder: toolhead['extruder'] as String?,
              maxVelocity: _double(toolhead['max_velocity']),
              maxAccel: _double(toolhead['max_accel']),
            ),
      heaters: List.unmodifiable(heaters),
      temperatureSensors: List.unmodifiable(sensors),
      fans: List.unmodifiable(fans),
      filamentSensors: List.unmodifiable(filamentSensors),
    );
  }

  new _({
    required this.klippyState,
    required this.klippyMessage,
    required this.printState,
    required this.fileName,
    required this.printDuration,
    required this.totalDuration,
    required this.filamentUsedMm,
    required this.message,
    required this.currentLayer,
    required this.totalLayers,
    required this.progress,
    required this.displayMessage,
    required this.idleState,
    required this.speedFactor,
    required this.extrudeFactor,
    required this.toolhead,
    required this.heaters,
    required this.temperatureSensors,
    required this.fans,
    required this.filamentSensors,
  });

  /// `webhooks.state`: `startup`, `ready`, `shutdown` or `error`.
  final String? klippyState;

  /// `webhooks.state_message`, for example the reason of a shutdown.
  final String? klippyMessage;

  /// `print_stats.state`: `standby`, `printing`, `paused`, `complete`,
  /// `cancelled` or `error`.
  final String? printState;

  /// File of the current or last job; `null` if none is loaded.
  final String? fileName;

  /// Printing time of the job, without pauses.
  final Duration? printDuration;

  /// Wall-clock time of the job.
  final Duration? totalDuration;

  /// Filament used by the job in mm.
  final double? filamentUsedMm;

  /// `print_stats.message`, for example an error of the job.
  final String? message;

  /// Current layer, if the slicer reports layers.
  final int? currentLayer;

  /// Number of layers, if the slicer reports layers.
  final int? totalLayers;

  /// Progress from 0 to 1 (`display_status`, else `virtual_sdcard`).
  final double? progress;

  /// Message set by `M117`.
  final String? displayMessage;

  /// `idle_timeout.state`: `Idle`, `Ready` or `Printing` (busy).
  final String? idleState;

  /// Speed factor (1 is 100 %).
  final double? speedFactor;

  /// Extrusion factor (1 is 100 %).
  final double? extrudeFactor;

  /// Toolhead, if subscribed.
  final KlipperToolhead? toolhead;

  /// Extruders, bed, generic heaters and temperature fans.
  final List<KlipperHeater> heaters;

  /// Temperature sensors without heater.
  final List<KlipperTemperatureSensor> temperatureSensors;

  /// Fans, including temperature fans.
  final List<KlipperFan> fans;

  /// Filament runout sensors.
  final List<KlipperFilamentSensor> filamentSensors;

  static double? _double(Object? value) =>
      value is num ? value.toDouble() : null;

  static String? _text(Object? value) =>
      value is String && value.isNotEmpty ? value : null;

  static Duration? _seconds(Object? value) =>
      value is num ? Duration(milliseconds: (value * 1000).round()) : null;

  static List<double>? _doubles(Object? value) => value is List<dynamic>
      ? List.unmodifiable(value.whereType<num>().map((v) => v.toDouble()))
      : null;
}

/// Target range of a heater or temperature fan from Klipper's configuration
/// (`min_temp` and `max_temp`).
///
/// Klipper rejects a target outside this range; a target of 0 (off) is
/// always accepted.
final class KlipperHeaterLimits {
  /// Creates limits from `min_temp` and `max_temp`.
  const new({required this.min, required this.max, this.minExtrude});

  /// Reads `configfile.settings`: every section with `min_temp` and
  /// `max_temp` whose name is a heater (`extruder*`, `heater_bed`,
  /// `heater_generic <name>`) or `temperature_fan <name>`, keyed by object
  /// name. Other sections are skipped.
  static Map<String, KlipperHeaterLimits> fromSettings(Object? settings) {
    if (settings is! Map<String, dynamic>) return const {};
    final limits = <String, KlipperHeaterLimits>{};
    for (final MapEntry(:key, :value) in settings.entries) {
      if (value is! Map<String, dynamic>) continue;
      final type = key.split(' ').first;
      final heater =
          KlipperObjects._extruder.hasMatch(type) ||
          type == 'heater_bed' ||
          type == 'heater_generic' ||
          type == 'temperature_fan';
      final min = value['min_temp'];
      final max = value['max_temp'];
      if (!heater || min is! num || max is! num || max < min) continue;
      final minExtrude = value['min_extrude_temp'];
      limits[key] = KlipperHeaterLimits(
        min: min.toDouble(),
        max: max.toDouble(),
        minExtrude: KlipperObjects._extruder.hasMatch(type) && minExtrude is num
            ? minExtrude.toDouble()
            : null,
      );
    }
    return Map.unmodifiable(limits);
  }

  /// Lowest target other than 0 (`min_temp`).
  final double min;

  /// Highest target (`max_temp`).
  final double max;

  /// Lowest temperature at which the extruder may move filament
  /// (`min_extrude_temp`); `null` for other heaters.
  final double? minExtrude;

  /// Whether Klipper accepts [target]: 0 (off) or within [min] and [max].
  bool accepts(double target) =>
      target == 0 || (target >= min && target <= max);

  @override
  String toString() => 'KlipperHeaterLimits($min, $max, $minExtrude)';
}
