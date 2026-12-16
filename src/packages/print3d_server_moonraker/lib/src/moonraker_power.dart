/// State of a power device.
enum MoonrakerPowerState {
  /// Powered on.
  on,

  /// Powered off.
  off,

  /// Initializing.
  init,

  /// The device reported an error.
  error,

  /// A state this package does not know yet.
  unknown;

  /// The state of a `status` value.
  static MoonrakerPowerState parse(Object? value) => switch (value) {
    'on' => on,
    'off' => off,
    'init' => init,
    'error' => error,
    _ => unknown,
  };
}

/// What to do with a power device.
enum MoonrakerPowerAction {
  /// Turn on.
  on,

  /// Turn off.
  off,

  /// Switch to the other state.
  toggle,
}

/// A power device configured in Moonraker (`[power <name>]`), for example a
/// smart plug of the printer.
final class MoonrakerPowerDevice {
  /// Creates a device.
  const new({
    required this.name,
    required this.state,
    this.type,
    this.lockedWhilePrinting = false,
  });

  /// Parses a power device status.
  factory fromJson(Map<String, dynamic> json) => MoonrakerPowerDevice(
    name: json['device'] as String? ?? '',
    state: MoonrakerPowerState.parse(json['status']),
    type: json['type'] as String?,
    lockedWhilePrinting: json['locked_while_printing'] == true,
  );

  /// Configured name.
  final String name;

  /// Current state.
  final MoonrakerPowerState state;

  /// Device type, for example `gpio`, `tasmota`, `shelly` or
  /// `homeassistant`.
  final String? type;

  /// Whether Moonraker refuses to switch the device while printing.
  final bool lockedWhilePrinting;

  @override
  String toString() => 'MoonrakerPowerDevice($name, ${state.name})';
}
