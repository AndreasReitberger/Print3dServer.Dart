/// An axis of the toolhead for [home].
///
/// [home]: https://www.klipper3d.org/G-Codes.html#g28
enum KlipperAxis {
  /// X axis.
  x,

  /// Y axis.
  y,

  /// Z axis.
  z,
}

/// A G-code macro of Klipper (`gcode_macro <name>`).
final class KlipperMacro {
  /// Creates a macro entry.
  const new(this.name, {this.description});

  /// Name as used in G-code, for example `PRINT_START`.
  final String name;

  /// Description from the macro's `description` option; Klipper reports
  /// `G-code macro` for macros without one.
  final String? description;

  /// Whether frontends hide the macro (its name starts with `_`).
  bool get isHidden => name.startsWith('_');

  @override
  String toString() => 'KlipperMacro($name)';
}

/// Whether a [KlipperGcodeLine] was sent to or answered by Klipper.
enum KlipperGcodeLineType {
  /// A command sent to Klipper.
  command,

  /// An answer of Klipper.
  response,
}

/// A line of Moonraker's G-code store (the console history).
final class KlipperGcodeLine {
  /// Creates a line.
  const new({required this.message, required this.time, required this.type});

  /// The command or answer text.
  final String message;

  /// When the line was sent or received.
  final DateTime time;

  /// Command or answer.
  final KlipperGcodeLineType type;

  @override
  String toString() => 'KlipperGcodeLine(${type.name}: $message)';
}

final _word = RegExp(r'^[A-Za-z0-9_]+$');

/// [value] if it is a G-code word (letters, digits, `_`), otherwise throws
/// an [ArgumentError] naming [name].
String gcodeWord(String value, String name) {
  final trimmed = value.trim();
  if (!_word.hasMatch(trimmed)) {
    throw ArgumentError.value(value, name, 'is not a valid name');
  }
  return trimmed;
}

/// The G-code line that runs [macro] with [params]
/// (`NAME KEY=value KEY="value with spaces"`).
///
/// Throws an [ArgumentError] for names or values that could inject G-code
/// (line breaks, `"`, `;`, `#` or invalid names).
String macroCall(String macro, [Map<String, Object> params = const {}]) {
  final buffer = StringBuffer(gcodeWord(macro, 'macro').toUpperCase());
  for (final MapEntry(:key, :value) in params.entries) {
    final name = gcodeWord(key, 'params').toUpperCase();
    final text = '$value';
    if (text.contains(RegExp(r'[\r\n";#]'))) {
      throw ArgumentError.value(value, name, 'contains forbidden characters');
    }
    buffer.write(
      text.isEmpty || text.contains(RegExp(r'\s'))
          ? ' $name="$text"'
          : ' $name=$text',
    );
  }
  return buffer.toString();
}

/// The G-code script for a toolhead move, kept apart from the G-code state
/// of a running print by `SAVE_GCODE_STATE`/`RESTORE_GCODE_STATE`.
String moveScript({
  double? x,
  double? y,
  double? z,
  double? e,
  double? feedrate,
  bool relative = true,
}) {
  final axes = {'X': x, 'Y': y, 'Z': z, 'E': e};
  if (axes.values.every((v) => v == null)) {
    throw ArgumentError('Give at least one of x, y, z or e');
  }
  for (final MapEntry(:key, :value) in axes.entries) {
    if (value != null && !value.isFinite) {
      throw ArgumentError.value(value, key.toLowerCase(), 'is not finite');
    }
  }
  if (feedrate != null && !(feedrate > 0 && feedrate.isFinite)) {
    throw ArgumentError.value(feedrate, 'feedrate', 'must be above 0');
  }
  final move = StringBuffer('G1');
  for (final MapEntry(:key, :value) in axes.entries) {
    if (value != null) move.write(' $key${_number(value)}');
  }
  if (feedrate != null) move.write(' F${_number(feedrate * 60)}');
  return [
    'SAVE_GCODE_STATE NAME=print3d_move',
    if (relative) 'G91' else 'G90',
    if (e != null) 'M83',
    move.toString(),
    'RESTORE_GCODE_STATE NAME=print3d_move',
  ].join('\n');
}

String _number(double value) {
  final text = value.toStringAsFixed(3);
  return text.contains('.') ? text.replaceFirst(RegExp(r'\.?0+$'), '') : text;
}
