import 'package:print3d_server_core/print3d_server_core.dart';

/// Id of the only printer of a Moonraker instance.
const moonrakerPrinterId = 'default';

/// Totals of the Moonraker job history (`/server/history/totals`).
final class MoonrakerHistoryTotals {
  /// Creates totals.
  const new({
    required this.totalJobs,
    required this.totalTime,
    required this.totalPrintTime,
    required this.totalFilamentUsedMm,
    this.longestJob,
    this.longestPrint,
  });

  /// Parses `job_totals`.
  factory fromJson(Map<String, dynamic> json) => MoonrakerHistoryTotals(
    totalJobs: (json['total_jobs'] as num? ?? 0).toInt(),
    totalTime: MoonrakerParsing.seconds(json['total_time']) ?? Duration.zero,
    totalPrintTime:
        MoonrakerParsing.seconds(json['total_print_time']) ?? Duration.zero,
    totalFilamentUsedMm: (json['total_filament_used'] as num? ?? 0).toDouble(),
    longestJob: MoonrakerParsing.seconds(json['longest_job']),
    longestPrint: MoonrakerParsing.seconds(json['longest_print']),
  );

  /// Number of jobs.
  final int totalJobs;

  /// Wall-clock time of all jobs.
  final Duration totalTime;

  /// Printing time of all jobs.
  final Duration totalPrintTime;

  /// Filament used by all jobs in millimetres.
  final double totalFilamentUsedMm;

  /// Longest job.
  final Duration? longestJob;

  /// Longest print.
  final Duration? longestPrint;
}

/// Parses Moonraker JSON into `print3d_server_core` models.
///
/// Casts throw a `TypeError` for unexpected shapes, which `guardRest` turns
/// into a `badResponse` error.
abstract final class MoonrakerParsing {
  /// The `result` of a Moonraker response.
  static T result<T>(Object? json) =>
      (json! as Map<String, dynamic>)['result'] as T;

  /// Files of `/server/files/list?root=gcodes`.
  static List<RemoteFile> files(List<dynamic> json) => [
    for (final f in json.cast<Map<String, dynamic>>()) file(f),
  ];

  /// One file entry (`path`, `modified`, `size`).
  static RemoteFile file(Map<String, dynamic> json) {
    final path = (json['path'] ?? json['filename']) as String;
    final slash = path.lastIndexOf('/');
    return RemoteFile(
      path: path,
      name: slash < 0 ? path : path.substring(slash + 1),
      printerId: moonrakerPrinterId,
      size: (json['size'] as num?)?.toInt(),
      modified: unixDate(json['modified']),
      group: slash < 0 ? null : path.substring(0, slash),
    );
  }

  /// Slicer metadata of `/server/files/metadata`; [path] is the file path
  /// used to resolve thumbnail paths.
  static SlicedFileMetadata metadata(Map<String, dynamic> json, String path) {
    final folder = path.contains('/')
        ? '${path.substring(0, path.lastIndexOf('/'))}/'
        : '';
    final length = (json['filament_total'] as num?)?.toDouble();
    final weight = (json['filament_weight_total'] as num?)?.toDouble();
    final type = json['filament_type'] as String?;
    return SlicedFileMetadata(
      estimatedPrintTime: seconds(json['estimated_time']),
      filament: [
        if (length != null || weight != null)
          FilamentUsage(
            lengthMm: length,
            weightG: weight,
            type: type?.split(';').first,
            name: (json['filament_name'] as String?)?.split(';').first,
          ),
      ],
      slicer: json['slicer'] as String?,
      slicerVersion: json['slicer_version'] as String?,
      layerHeightMm: (json['layer_height'] as num?)?.toDouble(),
      nozzleDiameterMm: (json['nozzle_diameter'] as num?)?.toDouble(),
      objectHeightMm: (json['object_height'] as num?)?.toDouble(),
      thumbnails: [
        for (final t
            in (json['thumbnails'] as List<dynamic>? ?? const [])
                .cast<Map<String, dynamic>>())
          Thumbnail(
            width: (t['width'] as num).toInt(),
            height: (t['height'] as num).toInt(),
            path: 'server/files/gcodes/$folder${t['relative_path']}',
          ),
      ]..sort((a, b) => (a.width * a.height).compareTo(b.width * b.height)),
    );
  }

  /// A job of `/server/history/list`.
  static PrintJob job(Map<String, dynamic> json) {
    final fileName = json['filename'] as String;
    final metadata = json['metadata'] as Map<String, dynamic>?;
    final used = (json['filament_used'] as num?)?.toDouble();
    return PrintJob(
      id: json['job_id'] as String,
      fileName: fileName.split('/').last,
      filePath: json['exists'] == false ? null : fileName,
      printerId: moonrakerPrinterId,
      status: jobStatus(json['status'] as String?),
      startedAt: unixDate(json['start_time']),
      endedAt: unixDate(json['end_time']),
      printDuration: seconds(json['print_duration']),
      totalDuration: seconds(json['total_duration']),
      filament: [
        if (used != null)
          FilamentUsage(
            lengthMm: used,
            type: (metadata?['filament_type'] as String?)?.split(';').first,
          ),
      ],
    );
  }

  /// Job status of the history.
  static PrintJobStatus jobStatus(String? status) => switch (status) {
    'completed' => PrintJobStatus.completed,
    'cancelled' => PrintJobStatus.cancelled,
    'in_progress' => PrintJobStatus.inProgress,
    'error' ||
    'klippy_shutdown' ||
    'klippy_disconnect' ||
    'interrupted' ||
    'server_exit' => PrintJobStatus.failed,
    _ => PrintJobStatus.unknown,
  };

  /// Printer state from `print_stats.state`.
  static PrinterState printerState(String? state) => switch (state) {
    'printing' => PrinterState.printing,
    'paused' => PrinterState.paused,
    'error' => PrinterState.error,
    'standby' || 'complete' || 'cancelled' => PrinterState.idle,
    _ => PrinterState.unknown,
  };

  /// The Klipper heater name for a sensor of `PrinterStatus.temperatures`
  /// (`heater_generic chamber` becomes `chamber`).
  ///
  /// Throws an [ArgumentError] for names that could inject G-code.
  static String heaterName(String sensor) {
    final name = sensor.trim().split(' ').last;
    if (!RegExp(r'^[A-Za-z0-9_]+$').hasMatch(name)) {
      throw ArgumentError.value(sensor, 'heater', 'is not a heater name');
    }
    return name;
  }

  /// Webcams of `server/webcams/list` or `notify_webcams_changed`;
  /// disabled ones are left out.
  static List<Webcam> webcams(Map<String, dynamic> result, Uri base) => [
    for (final cam
        in (result['webcams'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>())
      if (cam['enabled'] != false) webcam(cam, base),
  ];

  /// What relative webcam addresses such as `/webcam/?action=stream` refer
  /// to: the web server with Mainsail or Fluidd, not Moonraker itself. For
  /// Moonraker's own ports (7125, 7130 with TLS) that is the default port
  /// of the same host; behind a reverse proxy it is [base].
  static Uri webcamBase(Uri base) => switch ((base.scheme, base.port)) {
    ('http', 7125) => base.replace(port: 80),
    ('https', 7130) => base.replace(port: 443),
    _ => base,
  };

  /// A webcam entry of Moonraker (`server/webcams/item` and the list).
  static Webcam webcam(Map<String, dynamic> cam, Uri base) {
    final webBase = webcamBase(base);
    final rotation = (cam['rotation'] as num?)?.toInt() ?? 0;
    return Webcam(
      name: cam['name'] as String? ?? 'Webcam',
      id: cam['uid'] as String?,
      streamUri: resolveWebcamUri(webBase, cam['stream_url']),
      snapshotUri: resolveWebcamUri(webBase, cam['snapshot_url']),
      service: webcamService(cam['service'] as String?),
      rotation: const {0, 90, 180, 270}.contains(rotation) ? rotation : 0,
      flipHorizontal: cam['flip_horizontal'] == true,
      flipVertical: cam['flip_vertical'] == true,
      targetFps: (cam['target_fps'] as num?)?.toInt(),
      aspectRatio: parseAspectRatio(cam['aspect_ratio']),
    );
  }

  /// The [WebcamService] of a Moonraker `service` value.
  static WebcamService webcamService(String? service) => switch (service) {
    'mjpegstreamer' => WebcamService.mjpegStreamer,
    'mjpegstreamer-adaptive' => WebcamService.mjpegStreamerAdaptive,
    'uv4l-mjpeg' => WebcamService.uv4lMjpeg,
    'ipstream' => WebcamService.ipStream,
    'webrtc-camerastreamer' => WebcamService.webrtcCameraStreamer,
    'webrtc-go2rtc' => WebcamService.webrtcGo2rtc,
    'webrtc-mediamtx' => WebcamService.webrtcMediaMtx,
    'webrtc-janus' => WebcamService.webrtcJanus,
    'hlsstream' => WebcamService.hlsStream,
    'jmuxer-stream' => WebcamService.jmuxerStream,
    'iframe' => WebcamService.iframe,
    _ => WebcamService.unknown,
  };

  /// Merges a `status` object (from a query, a subscription or
  /// `notify_status_update`) into [state]; only changed fields are sent.
  static void mergeStatus(
    Map<String, Map<String, dynamic>> state,
    Object? changes,
  ) {
    if (changes is! Map<String, dynamic>) return;
    for (final MapEntry(:key, :value) in changes.entries) {
      if (value is Map<String, dynamic>) {
        (state[key] ??= {}).addAll(value);
      }
    }
  }

  /// Status from `/printer/objects/query` (`status` object).
  static PrinterStatus status(Map<String, dynamic> status) {
    final stats = status['print_stats'] as Map<String, dynamic>? ?? const {};
    final display =
        status['display_status'] as Map<String, dynamic>? ?? const {};
    final webhooks = status['webhooks'] as Map<String, dynamic>?;
    final klippyFailed =
        webhooks != null &&
        (webhooks['state'] == 'shutdown' || webhooks['state'] == 'error');
    final state = switch (webhooks?['state']) {
      'shutdown' || 'error' => PrinterState.error,
      'startup' => PrinterState.offline,
      _ => printerState(stats['state'] as String?),
    };
    final active =
        state == PrinterState.printing || state == PrinterState.paused;
    final progress = (display['progress'] as num?)?.toDouble();
    final printDuration = seconds(stats['print_duration']);
    Duration? remaining;
    if (active && progress != null && progress > 0 && printDuration != null) {
      final total = printDuration.inMilliseconds / progress;
      remaining = Duration(
        milliseconds: (total - printDuration.inMilliseconds).round(),
      );
    }
    final fileName = stats['filename'] as String?;
    return PrinterStatus(
      printerId: moonrakerPrinterId,
      state: state,
      fileName: active && fileName != null && fileName.isNotEmpty
          ? fileName
          : null,
      progress: active ? progress?.clamp(0, 1).toDouble() : null,
      printDuration: active ? printDuration : null,
      remaining: remaining,
      temperatures: [
        for (final MapEntry(:key, :value) in status.entries)
          if (value is Map<String, dynamic> && value['temperature'] is num)
            Temperature(
              sensor: key,
              actual: (value['temperature'] as num).toDouble(),
              target: (value['target'] as num?)?.toDouble(),
              power: (value['power'] as num?)?.toDouble(),
            ),
      ],
      message: klippyFailed
          ? _message(webhooks['state_message']) ?? _message(stats['message'])
          : _message(stats['message']),
    );
  }

  static String? _message(Object? value) =>
      value is String && value.isNotEmpty ? value : null;

  /// [value] seconds as [Duration].
  static Duration? seconds(Object? value) =>
      value is num ? Duration(milliseconds: (value * 1000).round()) : null;

  /// Unix time in (fractional) seconds as UTC [DateTime].
  static DateTime? unixDate(Object? value) => value is num
      ? DateTime.fromMillisecondsSinceEpoch((value * 1000).round(), isUtc: true)
      : null;
}
