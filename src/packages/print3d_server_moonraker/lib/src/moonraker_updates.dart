/// A software entry of Moonraker's update manager.
final class MoonrakerSoftware {
  /// Creates an entry.
  const new({
    required this.name,
    this.type,
    this.version,
    this.remoteVersion,
    this.rollbackVersion,
    this.channel,
    this.isValid = true,
    this.isDirty = false,
    this.isCorrupt = false,
    this.commitsBehind = 0,
    this.packageCount,
    this.warnings = const [],
    this.anomalies = const [],
  });

  /// Parses a `version_info` entry.
  factory fromJson(String key, Map<String, dynamic> json) => MoonrakerSoftware(
    name: json['name'] as String? ?? key,
    type: json['configured_type'] as String?,
    version: json['version'] as String?,
    remoteVersion: json['remote_version'] as String?,
    rollbackVersion: json['rollback_version'] as String?,
    channel: json['channel'] as String?,
    isValid: json['is_valid'] != false,
    isDirty: json['is_dirty'] == true,
    isCorrupt: json['corrupt'] == true,
    commitsBehind: (json['commits_behind'] as List<dynamic>?)?.length ?? 0,
    packageCount: (json['package_count'] as num?)?.toInt(),
    warnings: _strings(json['warnings']),
    anomalies: _strings(json['anomalies']),
  );

  static List<String> _strings(Object? value) => value is List
      ? List.unmodifiable([for (final v in value) '$v'])
      : const [];

  /// Name, for example `klipper`, `moonraker`, `mainsail` or `system`.
  final String name;

  /// Updater type, for example `git_repo`, `web`, `zip` or `system`.
  final String? type;

  /// Installed version.
  final String? version;

  /// Latest available version.
  final String? remoteVersion;

  /// Version a rollback returns to.
  final String? rollbackVersion;

  /// Update channel, for example `stable` or `dev`.
  final String? channel;

  /// Whether the installation is valid for updates.
  final bool isValid;

  /// Whether a git repository has local changes.
  final bool isDirty;

  /// Whether a git repository is corrupt and needs a recovery.
  final bool isCorrupt;

  /// Number of commits the installed version is behind.
  final int commitsBehind;

  /// Number of system packages with updates (only for `system`).
  final int? packageCount;

  /// Warnings of the update manager.
  final List<String> warnings;

  /// Anomalies of the installation (unofficial remote, detached HEAD).
  final List<String> anomalies;

  /// Whether an update is available.
  bool get hasUpdate {
    if (packageCount != null) return packageCount! > 0;
    if (commitsBehind > 0) return true;
    final remote = remoteVersion;
    return version != null &&
        remote != null &&
        remote != '?' &&
        remote != version;
  }

  @override
  String toString() => 'MoonrakerSoftware($name, $version)';
}

/// State of Moonraker's update manager.
final class MoonrakerUpdateStatus {
  /// Creates a status.
  const new({
    required this.busy,
    required this.software,
    this.githubRequestsRemaining,
  });

  /// Parses `machine/update/status` or `notify_update_refreshed`.
  factory fromJson(Map<String, dynamic> json) => MoonrakerUpdateStatus(
    busy: json['busy'] == true,
    githubRequestsRemaining: (json['github_requests_remaining'] as num?)
        ?.toInt(),
    software: List.unmodifiable([
      for (final MapEntry(:key, :value)
          in (json['version_info'] as Map<String, dynamic>? ?? const {})
              .entries)
        if (value is Map<String, dynamic>)
          MoonrakerSoftware.fromJson(key, value),
    ]),
  );

  /// Whether an update or refresh is running.
  final bool busy;

  /// Installed software.
  final List<MoonrakerSoftware> software;

  /// GitHub API requests left before the rate limit applies.
  final int? githubRequestsRemaining;

  /// Software with an available update.
  List<MoonrakerSoftware> get updatable =>
      software.where((s) => s.hasUpdate).toList();
}

/// A progress message of a running update (`notify_update_response`).
final class MoonrakerUpdateResponse {
  /// Creates a message.
  const new({
    required this.application,
    required this.message,
    this.processId,
    this.complete = false,
  });

  /// Reads the first parameter of the notification.
  factory fromJson(Map<String, dynamic> json) => MoonrakerUpdateResponse(
    application: json['application'] as String? ?? '',
    message: json['message'] as String? ?? '',
    processId: (json['proc_id'] as num?)?.toInt(),
    complete: json['complete'] == true,
  );

  /// The software that is updating.
  final String application;

  /// Status or output of the update.
  final String message;

  /// Moonraker's id of this update.
  final int? processId;

  /// Whether the update finished; the last message of the update.
  final bool complete;

  @override
  String toString() => 'MoonrakerUpdateResponse($application, $message)';
}
