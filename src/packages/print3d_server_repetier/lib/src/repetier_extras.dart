/// A command the server runs on its host (`listExternalCommands`), for
/// example "Shutdown" or "Start webcam streamer".
final class RepetierExternalCommand {
  /// Creates an external command entry.
  const new({required this.id, required this.name, this.confirm});

  /// Command id, as used by `RepetierClient.runExternalCommand`.
  final int id;

  /// Display name.
  final String name;

  /// Question to ask the user before running the command, if any.
  final String? confirm;

  @override
  String toString() => 'RepetierExternalCommand($id, $name)';
}

/// A web call configured on the server (`webCallsList`).
///
/// Only what an app needs to show and run it: the target URL and the POST
/// body stay on the server, since they may hold credentials of other hosts.
final class RepetierWebCall {
  /// Creates a web call entry.
  const new({
    required this.name,
    this.displayName,
    this.question,
    this.icon,
    this.printerId,
    this.showInMenu = false,
    this.position,
  });

  /// Internal name, as used by `RepetierClient.executeWebCall`.
  final String name;

  /// Name to show.
  final String? displayName;

  /// Question to ask the user before running the call, if any.
  final String? question;

  /// Icon of the web interface (SVG markup or name).
  final String? icon;

  /// Printer slug the call belongs to, `null` for all printers.
  final String? printerId;

  /// Whether the web interface shows it in the menu.
  final bool showInMenu;

  /// Sort position.
  final int? position;

  @override
  String toString() => 'RepetierWebCall($name)';
}

/// A GPIO pin configured on the server (`GPIOGetList`).
final class RepetierGpioPin {
  /// Creates a pin entry.
  const new({
    required this.name,
    this.uuid,
    this.displayName,
    this.description,
    this.state,
    this.printerId,
    this.showInMenu = false,
    this.confirm = false,
    this.error,
  });

  /// Name of the pin.
  final String name;

  /// Unique id of the pin.
  final String? uuid;

  /// Name to show.
  final String? displayName;

  /// Description.
  final String? description;

  /// Current state (on or off), if known.
  final bool? state;

  /// Printer slug the pin belongs to, `null` for the server.
  final String? printerId;

  /// Whether the web interface shows it in the menu.
  final bool showInMenu;

  /// Whether the user has to confirm switching the pin.
  final bool confirm;

  /// Error the server reports for the pin.
  final String? error;

  @override
  String toString() => 'RepetierGpioPin($name, state: $state)';
}

/// A printer script (`getScript`).
final class RepetierScript {
  /// Creates a script.
  const new({required this.name, required this.content});

  /// Script name, for example `start`, `end`, `kill`, `pause`.
  final String name;

  /// G-code of the script.
  final String content;

  @override
  String toString() => 'RepetierScript($name)';
}

/// A G-code command configured for a printer in the web interface.
final class RepetierQuickCommand {
  /// Creates a command.
  const new({
    required this.name,
    required this.gcode,
    this.icon,
    this.whilePrinting = false,
  });

  /// Name to show.
  final String name;

  /// G-code, one command per line.
  final String gcode;

  /// Icon name of the web interface.
  final String? icon;

  /// Whether the web interface also offers the command during a print.
  final bool whilePrinting;

  @override
  String toString() => 'RepetierQuickCommand($name)';
}

/// A line of the printer communication (`response`).
final class RepetierConsoleLine {
  /// Creates a console line.
  const new({
    required this.id,
    required this.text,
    required this.type,
    this.time,
  });

  /// Line id; ask for lines after the highest id to poll.
  final int id;

  /// Text of the line.
  final String text;

  /// Raw type of the server: 1 command sent, 2 acknowledgement or
  /// temperatures, 4 other answer or message; further values mark received,
  /// system, warning and error lines.
  final int type;

  /// Time of day as reported by the server, for example `19:55:50`.
  final String? time;

  /// Whether the line was sent to the printer.
  bool get isCommand => type == 1;

  @override
  String toString() => 'RepetierConsoleLine($id: $text)';
}

/// Lines of the printer communication and the id to continue from.
final class RepetierConsoleLog {
  /// Creates a console log.
  const new({required this.lines, required this.lastId});

  /// Lines, oldest first.
  final List<RepetierConsoleLine> lines;

  /// Highest line id of the server; pass it as `start` to get newer lines.
  final int lastId;
}
