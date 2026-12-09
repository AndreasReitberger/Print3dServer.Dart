import 'package:print3d_server_core/print3d_server_core.dart';

/// Id of the single printer behind a PrusaLink connection.
const prusaLinkPrinterId = 'prusalink';

/// Parsing of PrusaLink `/api/v1` responses.
abstract final class PrusaLinkParsing {
  /// Maps `printer.state` of `/api/v1/status`.
  static PrinterState printerState(String? state) => switch (state) {
    'IDLE' || 'READY' || 'FINISHED' || 'STOPPED' => PrinterState.idle,
    'PRINTING' => PrinterState.printing,
    // ATTENTION: the print waits for the user (filament runout, crash).
    'PAUSED' || 'ATTENTION' => PrinterState.paused,
    'ERROR' => PrinterState.error,
    _ => PrinterState.unknown,
  };

  /// Builds a status from `/api/v1/status` and, if a job runs, `/api/v1/job`.
  static PrinterStatus status(
    Map<String, dynamic> status,
    Map<String, dynamic>? job,
  ) {
    final printer = status['printer'] as Map<String, dynamic>;
    final telemetry = status['job'] as Map<String, dynamic>?;
    final progress = toDouble(telemetry?['progress'] ?? job?['progress']);
    final printing = toInt(
      telemetry?['time_printing'] ?? job?['time_printing'],
    );
    final remaining = toInt(
      telemetry?['time_remaining'] ?? job?['time_remaining'],
    );
    final file = job?['file'] as Map<String, dynamic>?;
    return PrinterStatus(
      printerId: prusaLinkPrinterId,
      state: printerState(printer['state'] as String?),
      fileName: file == null
          ? null
          : (file['display_name'] ?? file['name']) as String?,
      progress: progress == null ? null : (progress / 100).clamp(0, 1),
      printDuration: printing == null ? null : Duration(seconds: printing),
      remaining: remaining == null || remaining < 0
          ? null
          : Duration(seconds: remaining),
      temperatures: [
        if (toDouble(printer['temp_nozzle']) case final actual?)
          Temperature(
            sensor: 'nozzle',
            actual: actual,
            target: toDouble(printer['target_nozzle']),
          ),
        if (toDouble(printer['temp_bed']) case final actual?)
          Temperature(
            sensor: 'bed',
            actual: actual,
            target: toDouble(printer['target_bed']),
          ),
      ],
    );
  }

  /// Storage paths (`usb`, `local`, ...) of available storages.
  static List<String> storages(Map<String, dynamic> json) => [
    for (final entry in json['storage_list'] as List<dynamic>)
      if ((entry as Map<String, dynamic>)['available'] != false)
        _trimSlashes(entry['path'] as String),
  ];

  /// Writable storage paths, best first (USB before internal storage).
  static List<String> writableStorages(Map<String, dynamic> json) => [
    for (final entry in json['storage_list'] as List<dynamic>)
      if ((entry as Map<String, dynamic>)['available'] != false &&
          entry['read_only'] != true)
        _trimSlashes(entry['path'] as String),
  ];

  /// A file entry of a folder listing; `null` for folders.
  ///
  /// [folder] is the API path of the folder (`usb/PARTS`), [group] its
  /// display path below the storage, if any.
  static RemoteFile? file(
    Map<String, dynamic> entry,
    String folder, {
    String? group,
  }) {
    final type = entry['type'] as String?;
    if (type == 'FOLDER' || entry['children'] != null) return null;
    final name = entry['name'] as String;
    final refs = entry['refs'] as Map<String, dynamic>?;
    final modified = toInt(entry['m_timestamp']);
    return RemoteFile(
      path: '$folder/$name',
      name: (entry['display_name'] ?? name) as String,
      printerId: prusaLinkPrinterId,
      size: toInt(entry['size']),
      modified: modified == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(modified * 1000, isUtc: true),
      group: group,
      serverId: refs?['download'] as String?,
    );
  }

  /// Whether a folder listing entry is a folder.
  static bool isFolder(Map<String, dynamic> entry) => entry['type'] == 'FOLDER';

  /// Whether a file is a print file (G-code, binary G-code, SL1).
  static bool isPrintFile(Map<String, dynamic> entry) {
    final type = entry['type'] as String?;
    if (type != null) return type == 'PRINT_FILE';
    final name = ((entry['display_name'] ?? entry['name']) as String)
        .toLowerCase();
    return name.endsWith('.gcode') ||
        name.endsWith('.bgcode') ||
        name.endsWith('.gco') ||
        name.endsWith('.bgc');
  }

  /// Slicer metadata from the `meta` and `refs` of a file detail.
  static SlicedFileMetadata? metadata(Map<String, dynamic> json) {
    final meta = json['meta'] as Map<String, dynamic>?;
    final refs = json['refs'] as Map<String, dynamic>?;
    if (meta == null || meta.isEmpty) return null;
    final seconds = toInt(meta['estimated_print_time'] ?? meta['print_time']);
    return SlicedFileMetadata(
      estimatedPrintTime: seconds == null || seconds <= 0
          ? null
          : Duration(seconds: seconds),
      filament: _filament(meta),
      layerHeightMm: toDouble(meta['layer_height']),
      nozzleDiameterMm: toDouble(
        meta['nozzle_diameter'] ?? _first(meta['nozzle_diameter per tool']),
      ),
      objectHeightMm: toDouble(meta['max_layer_z']),
      thumbnails: [
        for (final key in const ['icon', 'thumbnail'])
          if (refs?[key] case final String path)
            Thumbnail(width: 0, height: 0, path: path),
      ],
    );
  }

  static List<FilamentUsage> _filament(Map<String, dynamic> meta) {
    final lengths = _list(meta['filament used [mm] per tool']);
    final weights = _list(meta['filament used [g] per tool']);
    final volumes = _list(meta['filament used [cm3] per tool']);
    final types = _list(meta['filament_type per tool']);
    final tools = [
      lengths.length,
      weights.length,
      volumes.length,
    ].reduce((a, b) => a > b ? a : b);
    if (tools > 0) {
      return [
        for (var i = 0; i < tools; i++)
          if (_at(lengths, i) != null ||
              _at(weights, i) != null ||
              _at(volumes, i) != null)
            FilamentUsage(
              tool: i,
              lengthMm: toDouble(_at(lengths, i)),
              weightG: toDouble(_at(weights, i)),
              volumeCm3: toDouble(_at(volumes, i)),
              type: _at(types, i) as String?,
            ),
      ];
    }
    final length = toDouble(meta['filament used [mm]']);
    final weight = toDouble(meta['filament used [g]']);
    final volume = toDouble(meta['filament used [cm3]']);
    if (length == null && weight == null && volume == null) return const [];
    return [
      FilamentUsage(
        lengthMm: length,
        weightG: weight,
        volumeCm3: volume,
        type: meta['filament_type'] as String?,
        name: meta['material_name'] as String?,
      ),
    ];
  }

  /// Cameras of `/api/v1/cameras`.
  static List<({String id, String name})> cameras(List<dynamic> json) => [
    for (final entry in json.cast<Map<String, dynamic>>())
      if (entry['connected'] != false)
        (
          id: entry['camera_id'] as String,
          name:
              ((entry['config'] as Map<String, dynamic>?)?['name'] ??
                      entry['camera_id'])
                  as String,
        ),
  ];

  /// Reads a number that may come as string (`"0.2"`, `"20%"`).
  static double? toDouble(Object? value) => switch (value) {
    num() => value.toDouble(),
    String() => double.tryParse(value.replaceAll('%', '').trim()),
    _ => null,
  };

  /// Reads an integer that may come as double or string.
  static int? toInt(Object? value) => toDouble(value)?.round();

  static List<Object?> _list(Object? value) => switch (value) {
    List<dynamic>() => value,
    // PrusaSlicer writes per-tool values as "1.2, 3.4".
    String() when value.contains(',') =>
      value.split(',').map((v) => v.trim()).toList(),
    _ => const [],
  };

  static Object? _at(List<Object?> list, int index) {
    if (index >= list.length) return null;
    final value = list[index];
    // Tools without filament report 0.
    return value == 0 || value == '0' ? null : value;
  }

  static Object? _first(Object? value) =>
      value is List && value.isNotEmpty ? value.first : null;

  static String _trimSlashes(String path) =>
      path.replaceAll(RegExp(r'^/+|/+$'), '');
}
