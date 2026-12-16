import 'package:print3d_server_core/print3d_server_core.dart';

/// A job in the queue of a printer (`listJobs`).
final class RepetierQueuedJob {
  /// Creates a queue entry.
  const new({
    required this.id,
    required this.name,
    required this.printerId,
    this.group,
    this.state,
    this.size,
    this.created,
    this.estimatedPrintTime,
    this.filament = const [],
    this.progress,
    this.repeat,
    this.notes,
    this.thumbnails = const [],
  });

  /// Job id, as used by `RepetierClient.startQueuedJob` and
  /// `RepetierClient.removeQueuedJob`.
  final String id;

  /// Name of the job (the model name).
  final String name;

  /// Printer slug of the queue.
  final String printerId;

  /// Model group the job came from.
  final String? group;

  /// Raw state of the server, for example `running` for the job that is
  /// printing.
  final String? state;

  /// Size of the G-code in bytes.
  final int? size;

  /// When the job was added.
  final DateTime? created;

  /// Print time estimated by the server's analysis.
  final Duration? estimatedPrintTime;

  /// Filament per extruder.
  final List<FilamentUsage> filament;

  /// Progress from 0 to 1 while the job prints.
  final double? progress;

  /// How often the job is printed.
  final int? repeat;

  /// Notes of the job.
  final String? notes;

  /// Server-rendered images (`dyn/render_image?q=jobs`), smallest first;
  /// load them with `RepetierClient.thumbnailBytes`.
  final List<Thumbnail> thumbnails;

  /// Whether this is the job that is printing.
  bool get isRunning => state == 'running';

  @override
  String toString() => 'RepetierQueuedJob($id, $name)';
}

/// A message of the server (`messages`), for example a finished print or a
/// pause that waits for the user.
final class RepetierMessage {
  /// Creates a message.
  const new({
    required this.id,
    required this.text,
    this.link,
    this.printerId,
    this.date,
    this.pausesPrinter = false,
  });

  /// Message id, as used by `RepetierClient.dismissMessage`.
  final int id;

  /// Message text.
  final String text;

  /// Link the server attached, relative to the server.
  final String? link;

  /// Printer slug the message belongs to, `null` for server messages.
  final String? printerId;

  /// Date as reported by the server (its format is not fixed).
  final String? date;

  /// Whether the printer waits for this message; dismiss it with
  /// `unpause: true` to continue.
  final bool pausesPrinter;

  @override
  String toString() => 'RepetierMessage($id, $text)';
}
