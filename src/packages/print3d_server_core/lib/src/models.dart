import 'dart:typed_data';

import 'package:print3d_server_core/src/enums.dart';

/// Result of a connection test.
final class ServerInfo {
  /// Creates server information.
  const new({
    required this.type,
    this.name,
    this.version,
    this.apiVersion,
    this.authenticated = true,
  });

  /// Server software.
  final PrintServerType type;

  /// Instance name reported by the server, if any.
  final String? name;

  /// Server software version, for example `1.10.2`.
  final String? version;

  /// API version, if the server reports one separately.
  final String? apiVersion;

  /// Whether the credentials were accepted.
  final bool authenticated;

  @override
  String toString() => 'ServerInfo(${type.name} $version)';
}

/// A printer managed by a server. Single-printer servers report one.
final class RemotePrinter {
  /// Creates a printer.
  const new({
    required this.id,
    required this.name,
    this.state = PrinterState.unknown,
  });

  /// Id used in other calls (`printerId`), for example a Repetier slug.
  final String id;

  /// Display name.
  final String name;

  /// Current state, if known.
  final PrinterState state;

  @override
  String toString() => 'RemotePrinter($id, ${state.name})';
}

/// A file stored on the server.
final class RemoteFile {
  /// Creates a file entry.
  const new({
    required this.path,
    required this.name,
    this.printerId,
    this.size,
    this.modified,
    this.group,
    this.serverId,
  });

  /// Path relative to the server's file root, used for metadata/download.
  final String path;

  /// File name for display.
  final String name;

  /// Printer the file belongs to (Repetier stores files per printer).
  final String? printerId;

  /// Size in bytes.
  final int? size;

  /// Last modification time.
  final DateTime? modified;

  /// Folder or group name, if the server groups files.
  final String? group;

  /// Server-specific id, if paths are not unique (Repetier model id).
  final String? serverId;

  @override
  String toString() => 'RemoteFile($path)';
}

/// Filament used by one tool (extruder).
final class FilamentUsage {
  /// Creates a usage entry.
  const new({
    this.tool = 0,
    this.lengthMm,
    this.volumeCm3,
    this.weightG,
    this.type,
    this.name,
  });

  /// Tool index, starting at 0.
  final int tool;

  /// Length in millimetres.
  final double? lengthMm;

  /// Volume in cubic centimetres.
  final double? volumeCm3;

  /// Weight in grams, if the slicer or server reports it.
  final double? weightG;

  /// Material type, for example `PLA`.
  final String? type;

  /// Filament name from the slicer profile.
  final String? name;

  @override
  String toString() => 'FilamentUsage(T$tool, ${lengthMm}mm, ${weightG}g)';
}

/// A thumbnail embedded in a sliced file.
final class Thumbnail {
  /// Creates a thumbnail reference.
  const new({required this.width, required this.height, this.path, this.bytes});

  /// Width in pixels, 0 if the server does not report it.
  final int width;

  /// Height in pixels, 0 if the server does not report it.
  final int height;

  /// Path or URI to fetch the image, relative to the server, if not inline.
  final String? path;

  /// Image bytes (PNG), if delivered inline.
  final Uint8List? bytes;
}

/// Slicer metadata of a file.
final class SlicedFileMetadata {
  /// Creates metadata.
  const new({
    this.estimatedPrintTime,
    this.filament = const [],
    this.slicer,
    this.slicerVersion,
    this.layerHeightMm,
    this.nozzleDiameterMm,
    this.objectHeightMm,
    this.thumbnails = const [],
  });

  /// Print time estimated by the slicer or server.
  final Duration? estimatedPrintTime;

  /// Filament per tool.
  final List<FilamentUsage> filament;

  /// Slicer name, for example `PrusaSlicer`.
  final String? slicer;

  /// Slicer version.
  final String? slicerVersion;

  /// Layer height in millimetres.
  final double? layerHeightMm;

  /// Nozzle diameter in millimetres.
  final double? nozzleDiameterMm;

  /// Object height in millimetres.
  final double? objectHeightMm;

  /// Thumbnails, largest last if the server orders them.
  final List<Thumbnail> thumbnails;

  /// Total filament length of all tools in millimetres, if known.
  double? get totalLengthMm => _sum((f) => f.lengthMm);

  /// Total filament weight of all tools in grams, if known.
  double? get totalWeightG => _sum((f) => f.weightG);

  double? _sum(double? Function(FilamentUsage f) value) {
    final values = filament.map(value).whereType<double>().toList();
    return values.isEmpty ? null : values.reduce((a, b) => a + b);
  }
}

/// A print job from the server's history.
final class PrintJob {
  /// Creates a job.
  const new({
    required this.id,
    required this.fileName,
    this.printerId,
    this.filePath,
    this.status = PrintJobStatus.unknown,
    this.startedAt,
    this.endedAt,
    this.printDuration,
    this.totalDuration,
    this.filament = const [],
  });

  /// Server-side job id.
  final String id;

  /// Printed file name.
  final String fileName;

  /// Path of the printed file, if it still exists.
  final String? filePath;

  /// Printer that printed the job.
  final String? printerId;

  /// Outcome.
  final PrintJobStatus status;

  /// Start time.
  final DateTime? startedAt;

  /// End time.
  final DateTime? endedAt;

  /// Time spent printing (without pauses), if reported.
  final Duration? printDuration;

  /// Wall-clock time from start to end, if reported.
  final Duration? totalDuration;

  /// Filament actually used.
  final List<FilamentUsage> filament;

  @override
  String toString() => 'PrintJob($id, $fileName, ${status.name})';
}

/// A temperature reading.
final class Temperature {
  /// Creates a reading.
  const new({
    required this.sensor,
    required this.actual,
    this.target,
    this.power,
  });

  /// Sensor name, for example `extruder`, `heater_bed`, `tool0`, `bed`.
  final String sensor;

  /// Current temperature in °C.
  final double actual;

  /// Target temperature in °C, if heated.
  final double? target;

  /// Heater power (duty cycle) from 0 to 1, if the server reports it.
  final double? power;
}

/// Current status of a printer.
final class PrinterStatus {
  /// Creates a status.
  const new({
    required this.printerId,
    required this.state,
    this.fileName,
    this.progress,
    this.printDuration,
    this.remaining,
    this.temperatures = const [],
    this.message,
  });

  /// The printer.
  final String printerId;

  /// Coarse state.
  final PrinterState state;

  /// File being printed.
  final String? fileName;

  /// Progress from 0 to 1.
  final double? progress;

  /// Time printed so far.
  final Duration? printDuration;

  /// Estimated remaining time.
  final Duration? remaining;

  /// Temperatures of heaters and sensors.
  final List<Temperature> temperatures;

  /// Message of the server or printer for the current state, for example
  /// the reason of an error; `null` if there is none.
  final String? message;

  @override
  String toString() => 'PrinterStatus($printerId, ${state.name})';
}

/// One page of results; pass [nextCursor] to get the next page.
final class Page<T> {
  /// Creates a page.
  const new(this.items, {this.nextCursor, this.total});

  /// Items of this page.
  final List<T> items;

  /// Cursor for the next page, `null` on the last page.
  final String? nextCursor;

  /// Total number of items, if the server reports it.
  final int? total;

  /// Whether more pages follow.
  bool get hasMore => nextCursor != null;
}
