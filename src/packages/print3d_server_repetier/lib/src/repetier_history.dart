import 'package:print3d_server_core/print3d_server_core.dart';

/// A finished or running job of the Repetier-Server history
/// (`historyList`), with the fields [PrintJob] has no place for.
final class RepetierHistoryEntry {
  /// Creates a history entry.
  const new({
    required this.job,
    required this.statusCode,
    this.printerName,
    this.costs,
    this.notes,
    this.user,
    this.estimatedTime,
    this.pauseTime,
    this.hasReport = false,
  });

  /// The job as a core [PrintJob] (id, file, printer, times, filament).
  final PrintJob job;

  /// The raw `status` code of the server (1 finished, 2 aborted as far as
  /// known; see [PrintJob.status] for the mapped value).
  final int statusCode;

  /// Display name of the printer at the time of the job.
  final String? printerName;

  /// Costs the server computed for the job.
  final double? costs;

  /// Notes a user added to the job.
  final String? notes;

  /// User who started the job.
  final String? user;

  /// Print time the slicer estimated.
  final Duration? estimatedTime;

  /// Time the job was paused.
  final Duration? pauseTime;

  /// Whether the server has a PDF report, see
  /// `RepetierClient.historyReport`.
  final bool hasReport;

  @override
  String toString() => 'RepetierHistoryEntry(${job.id}, ${job.fileName})';
}

/// Statistics of one month of the history (`historySummary`).
final class RepetierHistorySummary {
  /// Creates a summary.
  const new({
    required this.year,
    required this.month,
    required this.jobs,
    required this.finished,
    required this.aborted,
    required this.printTime,
    required this.estimatedTime,
    required this.filamentMm,
    required this.costs,
  });

  /// Year of the month.
  final int year;

  /// Month from 1 to 12.
  final int month;

  /// Number of jobs.
  final int jobs;

  /// Jobs that finished.
  final int finished;

  /// Jobs that were aborted.
  final int aborted;

  /// Real print time of all jobs.
  final Duration printTime;

  /// Print time the slicer estimated for all jobs.
  final Duration estimatedTime;

  /// Filament used in mm.
  final double filamentMm;

  /// Costs of all jobs.
  final double costs;

  @override
  String toString() => 'RepetierHistorySummary($year-$month, $jobs jobs)';
}
