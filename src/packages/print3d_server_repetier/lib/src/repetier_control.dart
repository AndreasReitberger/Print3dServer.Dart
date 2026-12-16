/// An axis for `RepetierClient.home`.
enum RepetierAxis {
  /// X axis.
  x,

  /// Y axis.
  y,

  /// Z axis.
  z,
}

/// A fan of a printer (`fans` of `stateList`).
final class RepetierFan {
  /// Creates a fan entry.
  const new({required this.id, required this.on, required this.speed});

  /// Index of the fan, as used by `RepetierClient.setFan`.
  final int id;

  /// Whether the fan is on.
  final bool on;

  /// Speed from 0 to 1 (the fan's `voltage` of 0 to 255).
  final double speed;

  @override
  String toString() => 'RepetierFan($id, on: $on, speed: $speed)';
}

/// Extended state of one printer (its `stateList` entry) for a control
/// page. Values the server does not report are `null`.
final class RepetierPrinterState {
  /// Creates a printer state.
  const new({
    this.x,
    this.y,
    this.z,
    this.homed = const {},
    this.activeExtruder,
    this.extruderCount,
    this.speedFactor,
    this.flowFactor,
    this.fans = const [],
    this.layer,
    this.maxLayer,
    this.powerOn,
    this.lights,
    this.doorOpen,
    this.shutdownAfterPrint,
    this.firmware,
  });

  /// Position of the X axis in mm.
  final double? x;

  /// Position of the Y axis in mm.
  final double? y;

  /// Position of the Z axis in mm.
  final double? z;

  /// Axes the printer has homed (`hasXHome`, `hasYHome`, `hasZHome`).
  final Set<RepetierAxis> homed;

  /// Index of the active extruder.
  final int? activeExtruder;

  /// Number of extruders.
  final int? extruderCount;

  /// Speed factor in percent (100 is normal speed).
  final int? speedFactor;

  /// Flow factor in percent (100 is normal flow).
  final int? flowFactor;

  /// Fans of the printer.
  final List<RepetierFan> fans;

  /// Layer that is being printed.
  final int? layer;

  /// Number of layers of the job, if known.
  final int? maxLayer;

  /// Whether the printer's power supply is on.
  final bool? powerOn;

  /// Light intensity (0 is off).
  final int? lights;

  /// Whether the printer's door is open.
  final bool? doorOpen;

  /// Whether the server shuts the printer down after the print.
  final bool? shutdownAfterPrint;

  /// Firmware name and version.
  final String? firmware;

  @override
  String toString() =>
      'RepetierPrinterState(x: $x, y: $y, z: $z, layer: $layer)';
}
