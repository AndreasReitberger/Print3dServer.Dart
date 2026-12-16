/// State of Moonraker's job queue.
enum MoonrakerQueueState {
  /// Active: the next job is loaded when the current one is done.
  ready,

  /// Loading the next job (transition delay and G-code).
  loading,

  /// Asking Klipper to start the next job.
  starting,

  /// Not loading further jobs (paused by a user, after an error or after
  /// each job without automatic transition).
  paused,

  /// A state this package does not know yet.
  unknown;

  /// The state of a `queue_state` value.
  static MoonrakerQueueState parse(Object? value) => switch (value) {
    'ready' => ready,
    'loading' => loading,
    'starting' => starting,
    'paused' => paused,
    _ => unknown,
  };
}

/// A job waiting in Moonraker's job queue. The same file can be queued
/// more than once, each time with its own [id].
final class MoonrakerQueuedJob {
  /// Creates a queued job.
  const new({
    required this.id,
    required this.path,
    this.addedAt,
    this.timeInQueue,
  });

  /// Parses a queued job entry.
  factory fromJson(Map<String, dynamic> json) => MoonrakerQueuedJob(
    id: '${json['job_id']}',
    path: json['filename'] as String? ?? '',
    addedAt: json['time_added'] is num
        ? DateTime.fromMillisecondsSinceEpoch(
            ((json['time_added'] as num) * 1000).round(),
            isUtc: true,
          )
        : null,
    timeInQueue: json['time_in_queue'] is num
        ? Duration(
            milliseconds: ((json['time_in_queue'] as num) * 1000).round(),
          )
        : null,
  );

  /// Id of this queue entry.
  final String id;

  /// File path relative to the `gcodes` root.
  final String path;

  /// When the job was added.
  final DateTime? addedAt;

  /// How long the job has been waiting.
  final Duration? timeInQueue;

  @override
  String toString() => 'MoonrakerQueuedJob($id, $path)';
}

/// Content and state of Moonraker's job queue.
final class MoonrakerJobQueue {
  /// Creates a queue snapshot.
  const new({required this.state, required this.jobs});

  /// Parses a job queue status (`queued_jobs`, `queue_state`).
  factory fromJson(Map<String, dynamic> json) => MoonrakerJobQueue(
    state: MoonrakerQueueState.parse(json['queue_state']),
    jobs: _jobs(json['queued_jobs']) ?? const [],
  );

  /// State of the queue.
  final MoonrakerQueueState state;

  /// Waiting jobs, the next one first.
  final List<MoonrakerQueuedJob> jobs;

  @override
  String toString() => 'MoonrakerJobQueue(${state.name}, ${jobs.length} jobs)';
}

/// What changed in the job queue (`notify_job_queue_changed`).
enum MoonrakerJobQueueAction {
  /// The queue state changed.
  stateChanged,

  /// Jobs were added.
  jobsAdded,

  /// Jobs were removed.
  jobsRemoved,

  /// The next job was taken from the queue and started.
  jobLoaded,

  /// An action this package does not know yet.
  unknown,
}

/// A change of the job queue.
final class MoonrakerJobQueueEvent {
  /// Creates an event.
  const new({required this.action, required this.state, this.jobs});

  /// Parses the parameter of `notify_job_queue_changed`.
  factory fromJson(Map<String, dynamic> json) => MoonrakerJobQueueEvent(
    action: switch (json['action']) {
      'state_changed' => MoonrakerJobQueueAction.stateChanged,
      'jobs_added' => MoonrakerJobQueueAction.jobsAdded,
      'jobs_removed' => MoonrakerJobQueueAction.jobsRemoved,
      'job_loaded' => MoonrakerJobQueueAction.jobLoaded,
      _ => MoonrakerJobQueueAction.unknown,
    },
    state: MoonrakerQueueState.parse(json['queue_state']),
    jobs: _jobs(json['updated_queue']),
  );

  /// What happened.
  final MoonrakerJobQueueAction action;

  /// State of the queue after the change.
  final MoonrakerQueueState state;

  /// The jobs after the change, `null` if they did not change.
  final List<MoonrakerQueuedJob>? jobs;

  @override
  String toString() => 'MoonrakerJobQueueEvent(${action.name})';
}

List<MoonrakerQueuedJob>? _jobs(Object? value) => value is List
    ? List.unmodifiable([
        for (final job in value.whereType<Map<String, dynamic>>())
          MoonrakerQueuedJob.fromJson(job),
      ])
    : null;
