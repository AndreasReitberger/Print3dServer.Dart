import 'package:print3d_server_core/print3d_server_core.dart';

/// What changed in the job history (`notify_history_changed`).
enum MoonrakerHistoryAction {
  /// A job started and was added to the history.
  added,

  /// A running job ended: completed, cancelled or failed.
  finished,

  /// An action this package does not know yet.
  unknown,
}

/// A change of the job history, sent by Moonraker when a job is added or
/// finishes. Deleting jobs sends no event.
final class MoonrakerHistoryEvent {
  /// Creates an event.
  const new(this.action, this.job);

  /// What happened.
  final MoonrakerHistoryAction action;

  /// The job as stored in the history after the change.
  final PrintJob job;

  @override
  String toString() => 'MoonrakerHistoryEvent(${action.name}, ${job.id})';
}
