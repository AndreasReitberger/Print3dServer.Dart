import 'package:print3d_server_core/print3d_server_core.dart';

/// Id of the only printer of an OctoPrint instance.
const octoPrintPrinterId = 'default';

/// Parses OctoPrint JSON into `print3d_server_core` models.
///
/// Casts throw a `TypeError` for unexpected shapes, which `guardRest` turns
/// into a `badResponse` error.
abstract final class OctoPrintParsing {
  /// Files of `/api/files?recursive=true`, folders flattened.
  static List<RemoteFile> files(Map<String, dynamic> json) => [
    for (final entry in _maps(json['files'])) ..._flatten(entry),
  ];

  static Iterable<RemoteFile> _flatten(Map<String, dynamic> entry) sync* {
    if (entry['type'] == 'folder') {
      for (final child in _maps(entry['children'])) {
        yield* _flatten(child);
      }
      return;
    }
    yield file(entry);
  }

  /// One file entry (`/api/files/local/<path>`).
  static RemoteFile file(Map<String, dynamic> json) {
    final path = json['path'] as String? ?? json['name'] as String;
    final folder = path.contains('/')
        ? path.substring(0, path.lastIndexOf('/'))
        : null;
    return RemoteFile(
      path: path,
      name: json['display'] as String? ?? json['name'] as String,
      printerId: octoPrintPrinterId,
      size: (json['size'] as num?)?.toInt(),
      modified: _unixDate(json['date']),
      group: folder,
      serverId: json['origin'] as String?,
    );
  }

  /// Slicer data of a file entry, or `null` if OctoPrint has not analysed
  /// it yet.
  static SlicedFileMetadata? metadata(Map<String, dynamic> json) {
    final analysis = json['gcodeAnalysis'] as Map<String, dynamic>?;
    final thumbnail = json['thumbnail'] as String?;
    if (analysis == null && thumbnail == null) return null;
    final seconds = (analysis?['estimatedPrintTime'] as num?)?.toDouble();
    final dimensions = analysis?['dimensions'] as Map<String, dynamic>?;
    return SlicedFileMetadata(
      estimatedPrintTime: seconds == null
          ? null
          : Duration(milliseconds: (seconds * 1000).round()),
      filament: filament(analysis?['filament']),
      objectHeightMm: (dimensions?['height'] as num?)?.toDouble(),
      thumbnails: [
        if (thumbnail != null) Thumbnail(width: 0, height: 0, path: thumbnail),
      ],
    );
  }

  /// Filament per tool from `{"tool0": {"length": mm, "volume": cm3}}`.
  static List<FilamentUsage> filament(Object? json) {
    if (json is! Map<String, dynamic>) return const [];
    final usages = <FilamentUsage>[];
    for (final MapEntry(:key, :value) in json.entries) {
      if (value is! Map<String, dynamic>) continue;
      final tool = int.tryParse(key.replaceFirst('tool', ''));
      if (tool == null) continue;
      usages.add(
        FilamentUsage(
          tool: tool,
          lengthMm: (value['length'] as num?)?.toDouble(),
          volumeCm3: (value['volume'] as num?)?.toDouble(),
        ),
      );
    }
    return usages..sort((a, b) => a.tool.compareTo(b.tool));
  }

  /// Printer state from the `state.flags` of `/api/printer`.
  static PrinterState state(Map<String, dynamic> printer) {
    final state = printer['state'] as Map<String, dynamic>?;
    final flags = state?['flags'] as Map<String, dynamic>? ?? const {};
    bool flag(String name) => flags[name] == true;
    if (flag('error') || flag('closedOrError')) return PrinterState.error;
    if (flag('paused') || flag('pausing')) return PrinterState.paused;
    if (flag('printing') || flag('cancelling') || flag('finishing')) {
      return PrinterState.printing;
    }
    if (flag('operational') || flag('ready')) return PrinterState.idle;
    return PrinterState.unknown;
  }

  static String? _stateText(Map<String, dynamic>? printer) {
    final text = (printer?['state'] as Map<String, dynamic>?)?['text'];
    return text is String && text.isNotEmpty ? text : null;
  }

  /// Temperatures of `/api/printer` (`tool0`, `bed`, `chamber`, ...).
  static List<Temperature> temperatures(Map<String, dynamic> printer) {
    final json = printer['temperature'];
    if (json is! Map<String, dynamic>) return const [];
    return [
      for (final MapEntry(:key, :value) in json.entries)
        if (value is Map<String, dynamic> && value['actual'] is num)
          Temperature(
            sensor: key,
            actual: (value['actual'] as num).toDouble(),
            target: (value['target'] as num?)?.toDouble(),
          ),
    ];
  }

  /// Status from `/api/printer` (or `null` if not connected) and
  /// `/api/job`.
  static PrinterStatus status(
    Map<String, dynamic>? printer,
    Map<String, dynamic> job,
  ) {
    final file =
        (job['job'] as Map<String, dynamic>?)?['file'] as Map<String, dynamic>?;
    final progress = job['progress'] as Map<String, dynamic>?;
    final completion = (progress?['completion'] as num?)?.toDouble();
    final state = printer == null
        ? PrinterState.offline
        : OctoPrintParsing.state(printer);
    final active =
        state == PrinterState.printing || state == PrinterState.paused;
    return PrinterStatus(
      printerId: octoPrintPrinterId,
      state: state,
      fileName: active ? (file?['name'] as String?) : null,
      progress: active && completion != null
          ? (completion / 100).clamp(0, 1).toDouble()
          : null,
      printDuration: active ? _seconds(progress?['printTime']) : null,
      remaining: active ? _seconds(progress?['printTimeLeft']) : null,
      temperatures: printer == null ? const [] : temperatures(printer),
      message: state == PrinterState.error ? _stateText(printer) : null,
    );
  }

  /// The webcam of `/api/settings` (`webcam`), if enabled and set up.
  static List<Webcam> webcams(Map<String, dynamic> settings, Uri base) {
    final webcam = settings['webcam'] as Map<String, dynamic>?;
    if (webcam == null || webcam['webcamEnabled'] == false) return const [];
    final stream = resolveWebcamUri(base, webcam['streamUrl']);
    final snapshot = resolveWebcamUri(base, webcam['snapshotUrl']);
    if (stream == null && snapshot == null) return const [];
    final flipH = webcam['flipH'] == true;
    final flipV = webcam['flipV'] == true;
    final rotate = webcam['rotate90'] == true;
    return [
      Webcam(
        name: 'Webcam',
        streamUri: stream,
        snapshotUri: snapshot,
        // OctoPrint turns the image 90° counter-clockwise.
        rotation: rotate ? 270 : 0,
        flipHorizontal: flipH,
        flipVertical: flipV,
        aspectRatio: parseAspectRatio(webcam['streamRatio']),
      ),
    ];
  }

  /// Newest temperatures of a push message (`temps`), or `null` if it
  /// has none (OctoPrint only sends new readings).
  static List<Temperature>? pushTemperatures(Map<String, dynamic> message) {
    final temps = _maps(message['temps']).toList();
    if (temps.isEmpty) return null;
    final latest = Map<String, dynamic>.of(temps.last)..remove('time');
    return temperatures({'temperature': latest});
  }

  /// Status from a `current` or `history` push message; [temperatures]
  /// are the newest known readings.
  ///
  /// OctoPrint reports a disconnected printer with no state flags set.
  static PrinterStatus pushStatus(
    Map<String, dynamic> message,
    List<Temperature> temperatures,
  ) {
    final state = message['state'] as Map<String, dynamic>?;
    final flags = state?['flags'] as Map<String, dynamic>? ?? const {};
    final connected = flags.values.any((v) => v == true);
    final status = OctoPrintParsing.status(
      connected ? {'state': state} : null,
      message,
    );
    return PrinterStatus(
      printerId: status.printerId,
      state: status.state,
      fileName: status.fileName,
      progress: status.progress,
      printDuration: status.printDuration,
      remaining: status.remaining,
      temperatures: connected ? temperatures : const [],
    );
  }

  static Duration? _seconds(Object? value) =>
      value is num ? Duration(seconds: value.round()) : null;

  static DateTime? _unixDate(Object? value) => value is num
      ? DateTime.fromMillisecondsSinceEpoch((value * 1000).round(), isUtc: true)
      : null;

  static Iterable<Map<String, dynamic>> _maps(Object? value) =>
      value is List ? value.whereType<Map<String, dynamic>>() : const [];
}
