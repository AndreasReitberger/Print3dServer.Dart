import 'package:print3d_server_core/print3d_server_core.dart';

/// Event type Prusa Connect stores when a print has ended; its payload
/// carries the filament used and the time spent printing.
const prusaConnectJobSettledEvent = 'com.prusa.connect.device.job.settled';

/// What a `job.settled` event says about one print.
typedef PrusaConnectSettledJob = ({
  double? filamentMm,
  Duration? printDuration,
});

/// Maps Prusa Connect JSON (`/api/v1`) to `print3d_server_core` models.
abstract final class PrusaConnectParsing {
  /// File extensions Prusa printers print.
  static const printFileExtensions = {'.gcode', '.bgcode', '.gco', '.g'};

  /// Maps a machine state (`/state` of the state tree) to [PrinterState].
  ///
  /// [connected] `false` is [PrinterState.offline]: Prusa Connect keeps
  /// the last reported state of a printer whose session has ended.
  static PrinterState printerState(String? state, {bool connected = true}) {
    if (!connected) return PrinterState.offline;
    return switch (state?.toUpperCase()) {
      'IDLE' ||
      'READY' ||
      'FINISHED' ||
      'STOPPED' ||
      'BUSY' => PrinterState.idle,
      'PRINTING' => PrinterState.printing,
      // ATTENTION: the printer waits for a person (filament runout, dialog).
      'PAUSED' || 'ATTENTION' => PrinterState.paused,
      'ERROR' => PrinterState.error,
      'OFFLINE' => PrinterState.offline,
      _ => PrinterState.unknown,
    };
  }

  /// The state tree of a device (`state`, keyed by JSON pointer).
  static Map<String, dynamic> stateTree(Map<String, dynamic> device) =>
      device['state'] as Map<String, dynamic>? ?? const {};

  /// Whether the device has an open session.
  static bool connected(Map<String, dynamic> device) =>
      device['connected'] as bool? ?? true;

  /// Builds a printer from a device of `GET /api/v1/devices`.
  static RemotePrinter printer(Map<String, dynamic> device) {
    final id = device['id'] as String;
    final name = device['name'] as String?;
    return RemotePrinter(
      id: id,
      name: name == null || name.isEmpty
          ? (device['serial'] ?? device['model'] ?? id) as String
          : name,
      state: printerState(
        stateTree(device)['/state'] as String?,
        connected: connected(device),
      ),
    );
  }

  /// Builds a status from `GET /api/v1/devices/{id}`.
  ///
  /// Values of the state tree win over the `job` summary, so a device kept
  /// up to date with [applyTelemetry] reports the newest readings.
  static PrinterStatus status(Map<String, dynamic> device) {
    final tree = stateTree(device);
    final job = device['job'] as Map<String, dynamic>?;
    final running = job != null && (job['running'] as bool? ?? true);
    final progress = running
        ? toDouble(tree['/job/progress'] ?? job['progress'])
        : null;
    final printing = running ? toInt(tree['/job/time_printing']) : null;
    final remainingS = running ? toInt(tree['/job/time_remaining']) : null;
    final remainingMs = running ? toInt(job['time_remaining_ms']) : null;
    return PrinterStatus(
      printerId: device['id'] as String,
      state: printerState(
        tree['/state'] as String?,
        connected: connected(device),
      ),
      fileName: running ? _fileName(job) : null,
      progress: progress == null ? null : (progress / 100).clamp(0, 1),
      printDuration: printing == null ? null : Duration(seconds: printing),
      remaining: remainingS != null
          ? Duration(seconds: remainingS)
          : remainingMs == null
          ? null
          : Duration(milliseconds: remainingMs),
      temperatures: temperatures(device),
      message: tree['/dialog/title'] as String?,
    );
  }

  static final _nozzleKey = RegExp(r'^/tools/(\d+)/nozzle_temp$');

  /// Nozzle, bed and chamber temperatures of a device, read from its state
  /// tree.
  ///
  /// Nozzles are `nozzle` on a single-tool printer and `nozzle0`,
  /// `nozzle1`, ... on a printer with several tools.
  static List<Temperature> temperatures(Map<String, dynamic> device) {
    final tree = stateTree(device);
    final tools = <int>[
      for (final key in tree.keys)
        if (_nozzleKey.firstMatch(key) case final match?)
          int.parse(match.group(1)!),
    ]..sort();
    final bed = toDouble(tree['/temperature/bed']);
    final chamber = toDouble(tree['/temperature/chamber']);
    return [
      for (final tool in tools)
        if (toDouble(tree['/tools/$tool/nozzle_temp']) case final actual?)
          Temperature(
            sensor: tools.length == 1 ? 'nozzle' : 'nozzle$tool',
            actual: actual,
            target: toDouble(tree['/tools/$tool/nozzle_target_temp']),
          ),
      if (bed != null)
        Temperature(
          sensor: 'bed',
          actual: bed,
          target: toDouble(tree['/temperature/bed_target']),
        ),
      if (chamber != null)
        Temperature(
          sensor: 'chamber',
          actual: chamber,
          target: toDouble(tree['/temperature/chamber_target']),
        ),
    ];
  }

  /// Writes a `device.telemetry.sampled` reading (`path`, `value`) into the
  /// state tree of [device]. Returns `false` if [data] is no reading.
  static bool applyTelemetry(
    Map<String, dynamic> device,
    Map<String, dynamic> data,
  ) {
    final path = data['path'];
    if (path is! String || !data.containsKey('value')) return false;
    final tree = device['state'];
    final state = tree is Map<String, dynamic> ? tree : <String, dynamic>{};
    state[path] = data['value'];
    device['state'] = state;
    return true;
  }

  /// Builds a job from `GET /api/v1/jobs` or `/api/v1/jobs/{id}`.
  ///
  /// [settled] adds what the `job.settled` event of the print said.
  static PrintJob job(
    Map<String, dynamic> json, {
    PrusaConnectSettledJob? settled,
  }) {
    final started = _date(json['started']);
    final ended = _date(json['ended']);
    final filament = settled?.filamentMm;
    return PrintJob(
      id: json['id'] as String,
      fileName: _fileName(json) ?? '',
      filePath: json['path'] as String?,
      printerId: json['device_id'] as String?,
      status: jobStatus(json),
      startedAt: started,
      endedAt: ended,
      printDuration: settled?.printDuration,
      totalDuration: started != null && ended != null
          ? ended.difference(started)
          : null,
      filament: [
        if (filament != null && filament > 0) FilamentUsage(lengthMm: filament),
      ],
    );
  }

  /// The status of a print: its `outcome` once it has ended.
  static PrintJobStatus jobStatus(Map<String, dynamic> json) {
    if (json['ended'] == null) return PrintJobStatus.inProgress;
    return switch (json['outcome']) {
      'finished' => PrintJobStatus.completed,
      'cancelled' => PrintJobStatus.cancelled,
      'failed' => PrintJobStatus.failed,
      _ => switch ((json['state'] as String?)?.toUpperCase()) {
        'FINISHED' => PrintJobStatus.completed,
        'STOPPED' => PrintJobStatus.cancelled,
        'ERROR' => PrintJobStatus.failed,
        _ => PrintJobStatus.unknown,
      },
    };
  }

  /// Reads the `job.settled` facts of `GET /api/v1/history/facts`, keyed
  /// by job id.
  static Map<String, PrusaConnectSettledJob> settledJobs(
    Iterable<Map<String, dynamic>> facts,
  ) => {
    for (final fact in facts)
      if (fact['type'] == prusaConnectJobSettledEvent)
        if (fact['payload'] case final Map<String, dynamic> payload)
          if (payload['job_id'] case final String id)
            id: (
              filamentMm: payload['filament_used_known'] == false
                  ? null
                  : toDouble(payload['filament_used_mm']),
              printDuration: switch (payload['time_printing_known'] == false
                  ? null
                  : toInt(payload['time_printing_s'])) {
                final int seconds => Duration(seconds: seconds),
                null => null,
              },
            ),
  };

  /// Whether a storage entry of `GET /api/v1/storages/{s}/files` is a
  /// folder.
  static bool isFolder(Map<String, dynamic> entry) =>
      entry['folder'] as bool? ?? false;

  /// Whether [path] names a file a printer prints.
  static bool isPrintFile(String path) {
    final dot = path.lastIndexOf('.');
    return dot >= 0 &&
        printFileExtensions.contains(path.substring(dot).toLowerCase());
  }

  /// Builds a file from a storage entry.
  ///
  /// The [RemoteFile.path] is `<storage>/<path in the storage>`, the
  /// [RemoteFile.serverId] the storage name and the [RemoteFile.group] the
  /// folder within the storage.
  static RemoteFile file(String storage, Map<String, dynamic> entry) {
    final path = _trimSlashes(entry['path'] as String);
    final slash = path.lastIndexOf('/');
    return RemoteFile(
      path: '$storage/$path',
      name: (entry['name'] as String?) ?? path.substring(slash + 1),
      size: toInt(entry['size']),
      modified: _date(entry['modified']),
      group: slash < 0 ? null : path.substring(0, slash),
      serverId: storage,
    );
  }

  /// Splits [file] into its storage and its path within the storage.
  static ({String storage, String path}) storagePath(RemoteFile file) {
    final path = _trimSlashes(file.path);
    final storage = file.serverId;
    if (storage != null && path.startsWith('$storage/')) {
      return (storage: storage, path: path.substring(storage.length + 1));
    }
    final slash = path.indexOf('/');
    if (slash <= 0) {
      throw PrintServerException(
        PrintServerErrorKind.notFound,
        message: 'Not a Prusa Connect storage path: ${file.path}',
      );
    }
    return (storage: path.substring(0, slash), path: path.substring(slash + 1));
  }

  /// Reads the `print` object of `GET /api/v1/storages/{s}/stat`, or `null`
  /// if the server read no print data from the file.
  ///
  /// [thumbnailPath] is the relative URI of the file's thumbnail.
  static SlicedFileMetadata? metadata(
    Map<String, dynamic> entry, {
    required String thumbnailPath,
  }) {
    final print = entry['print'];
    if (print is! Map<String, dynamic>) return null;
    final seconds = toInt(print['estimated_seconds']);
    final width = toInt(print['thumbnail_width']);
    final height = toInt(print['thumbnail_height']);
    return SlicedFileMetadata(
      estimatedPrintTime: seconds == null || seconds <= 0
          ? null
          : Duration(seconds: seconds),
      filament: _filament(print),
      layerHeightMm: toDouble(print['layer_height_mm']),
      nozzleDiameterMm: toDouble(print['nozzle_mm']),
      objectHeightMm: toDouble(print['max_layer_z_mm']),
      thumbnails: [
        if (width != null && height != null && width > 0 && height > 0)
          Thumbnail(width: width, height: height, path: thumbnailPath),
      ],
    );
  }

  static List<FilamentUsage> _filament(Map<String, dynamic> print) {
    final filaments = print['filaments'];
    final used = [
      if (filaments is List<dynamic>)
        for (final f in filaments.whereType<Map<String, dynamic>>())
          if (f['used'] != false &&
              (toDouble(f['filament_mm']) != null ||
                  toDouble(f['filament_g']) != null))
            FilamentUsage(
              tool: toInt(f['index']) ?? 0,
              lengthMm: toDouble(f['filament_mm']),
              weightG: toDouble(f['filament_g']),
              type: f['material'] as String?,
            ),
    ];
    if (used.isNotEmpty) return used;
    final length = toDouble(print['filament_mm']);
    final weight = toDouble(print['filament_g']);
    if (length == null && weight == null) return const [];
    return [
      FilamentUsage(
        lengthMm: length,
        weightG: weight,
        type: print['material'] as String?,
      ),
    ];
  }

  static String? _fileName(Map<String, dynamic> job) {
    if (job['display_name'] case final String name when name.isNotEmpty) {
      return name;
    }
    final path = job['path'] as String?;
    return path?.substring(path.lastIndexOf('/') + 1);
  }

  static DateTime? _date(Object? value) =>
      value is String ? DateTime.tryParse(value) : null;

  /// Reads a JSON number (or numeric string) as double.
  static double? toDouble(Object? value) => switch (value) {
    final num n => n.toDouble(),
    final String s => double.tryParse(s),
    _ => null,
  };

  /// Reads a JSON number (or numeric string) as int.
  static int? toInt(Object? value) => toDouble(value)?.round();

  static String _trimSlashes(String path) =>
      path.replaceAll(RegExp(r'^/+|/+$'), '');
}
