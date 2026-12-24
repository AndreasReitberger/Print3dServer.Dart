import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_repetier/src/repetier_control.dart';
import 'package:print3d_server_repetier/src/repetier_extras.dart';
import 'package:print3d_server_repetier/src/repetier_files.dart';
import 'package:print3d_server_repetier/src/repetier_history.dart';
import 'package:print3d_server_repetier/src/repetier_queue.dart';

/// Parses Repetier-Server JSON into `print3d_server_core` models.
///
/// Casts throw a `TypeError` for unexpected shapes, which `guardRest` turns
/// into a `badResponse` error.
abstract final class RepetierParsing {
  /// The list of a response that is either a list or `{"data": [...]}`.
  static List<Map<String, dynamic>> list(Object? json) {
    final value = json is Map<String, dynamic> ? json['data'] : json;
    return (value! as List<dynamic>).cast<Map<String, dynamic>>();
  }

  /// Throws if [json] is a Repetier error object such as
  /// `{"error": "Authorization required"}`.
  static void checkError(Object? json) {
    if (json is! Map<String, dynamic>) return;
    final error = json['error'];
    if (error is! String) return;
    final auth = error.toLowerCase().contains('authoriz');
    throw PrintServerException(
      auth ? PrintServerErrorKind.unauthorized : PrintServerErrorKind.server,
      message: auth ? 'Authorization required' : 'Server error',
    );
  }

  /// A printer of `/printer/list` or `listPrinter`.
  static RemotePrinter printer(Map<String, dynamic> json) => RemotePrinter(
    id: json['slug'] as String,
    name: json['name'] as String? ?? json['slug'] as String,
    state: state(json),
  );

  /// Printer state from `online`, `job` and `paused`.
  static PrinterState state(Map<String, dynamic> json) {
    final online = json['online'];
    final isOnline = online == true || (online is num && online > 0);
    if (!isOnline) return PrinterState.offline;
    if (json['paused'] == true) return PrinterState.paused;
    final job = json['job'] as String?;
    if (job != null && job.isNotEmpty && job != 'none') {
      return PrinterState.printing;
    }
    return PrinterState.idle;
  }

  /// A model of `listModels` for the printer [slug].
  static RemoteFile model(Map<String, dynamic> json, String slug) {
    final id = '${json['id']}';
    final name = json['name'] as String;
    final group = json['group'] as String?;
    return RemoteFile(
      path: group == null || group == '#' ? name : '$group/$name',
      name: name,
      printerId: slug,
      size: (json['length'] as num?)?.toInt(),
      modified: _millis(json['created']),
      group: group,
      serverId: id,
    );
  }

  /// Slicer data of a model entry, or `null` if it is not analysed yet.
  static SlicedFileMetadata? metadata(Map<String, dynamic> json, String slug) {
    final printTime = (json['printTime'] as num?)?.toDouble();
    final usage = (json['extruderUsage'] as List<dynamic>? ?? const [])
        .whereType<num>()
        .toList();
    final total = (json['filamentTotal'] as num?)?.toDouble();
    if ((printTime == null || printTime <= 0) && usage.isEmpty) return null;
    return SlicedFileMetadata(
      estimatedPrintTime: printTime == null
          ? null
          : Duration(milliseconds: (printTime * 1000).round()),
      filament: usage.isNotEmpty
          ? [
              for (var i = 0; i < usage.length; i++)
                FilamentUsage(tool: i, lengthMm: usage[i].toDouble()),
            ]
          : [if (total != null) FilamentUsage(lengthMm: total)],
      thumbnails: [renderImage('${json['id']}', slug, RepetierImageSize.large)],
    );
  }

  /// Path prefix of the server-rendered model images.
  static const renderImagePath = 'dyn/render_image';

  /// The rendered image of the model (or, with [job], the queued job)
  /// [id] of the printer [slug] in [size].
  ///
  /// Width and height are not known in advance, so both are 0.
  static Thumbnail renderImage(
    String id,
    String slug,
    RepetierImageSize size, {
    bool job = false,
  }) => Thumbnail(
    width: 0,
    height: 0,
    path:
        '$renderImagePath?q=${job ? 'jobs' : 'models'}'
        '&id=${Uri.encodeQueryComponent(id)}'
        '&slug=${Uri.encodeQueryComponent(slug)}&t=${size.code}',
  );

  /// A `listJobs` entry of the printer [slug].
  static RepetierQueuedJob queuedJob(Map<String, dynamic> json, String slug) {
    final id = '${json['id']}';
    final printTime = (json['printTime'] as num?)?.toDouble();
    final usage = (json['extruderUsage'] as List<dynamic>? ?? const [])
        .whereType<num>()
        .toList();
    final done = (json['done'] as num?)?.toDouble();
    String? text(String key) => switch (json[key]) {
      final String value when value.isNotEmpty => value,
      _ => null,
    };
    return RepetierQueuedJob(
      id: id,
      name: json['name'] as String? ?? id,
      printerId: slug,
      group: text('group'),
      state: text('state'),
      size: (json['length'] as num?)?.toInt(),
      created: _millis(json['created']),
      estimatedPrintTime: printTime == null || printTime <= 0
          ? null
          : _seconds(printTime),
      filament: [
        for (var i = 0; i < usage.length; i++)
          if (usage[i] > 0)
            FilamentUsage(tool: i, lengthMm: usage[i].toDouble()),
      ],
      progress: done == null ? null : (done / 100).clamp(0, 1).toDouble(),
      repeat: (json['repeat'] as num?)?.toInt(),
      notes: text('notes'),
      thumbnails: [
        for (final size in RepetierImageSize.values)
          renderImage(id, slug, size, job: true),
      ],
    );
  }

  /// A `messages` entry.
  static RepetierMessage message(Map<String, dynamic> json) {
    String? text(String key) => switch (json[key]) {
      final String value when value.isNotEmpty => value,
      _ => null,
    };
    return RepetierMessage(
      id: (json['id'] as num).toInt(),
      text: json['msg'] as String? ?? '',
      link: text('link'),
      printerId: text('slug'),
      date: text('date'),
      pausesPrinter: json['pause'] == true,
    );
  }

  /// Throws a server error if [json] reports `"ok": false`.
  static void checkOk(Object? json) {
    if (json is Map<String, dynamic> && json['ok'] == false) {
      throw const PrintServerException(
        PrintServerErrorKind.server,
        message: 'The server refused the request',
      );
    }
  }

  /// Group names of `listModelGroups` (`#` is the default group).
  static List<String> groupNames(Object? json) =>
      ((json! as Map<String, dynamic>)['groupNames'] as List<dynamic>? ??
              const [])
          .cast<String>();

  /// Storage space of `freeSpace`.
  static RepetierDiskSpace diskSpace(Object? json) {
    final map = json! as Map<String, dynamic>;
    return RepetierDiskSpace(
      available: (map['available'] as num).toInt(),
      capacity: (map['capacity'] as num).toInt(),
      free: (map['free'] as num).toInt(),
    );
  }

  /// Action and data that set [heater] (`extruder<n>`, `bed`, `bed<n>`,
  /// `chamber`, `chamber<n>`) to [target] °C.
  static (String, Map<String, Object?>) temperatureCommand(
    String heater,
    int target,
  ) {
    final match = RegExp(r'^(extruder|bed|chamber)(\d*)$').firstMatch(heater);
    if (match == null) {
      throw ArgumentError.value(heater, 'heater', 'is not a heater');
    }
    final index = int.tryParse(match[2]!) ?? 0;
    return switch (match[1]) {
      'extruder' => (
        'setExtruderTemperature',
        {'temperature': target, 'extruder': index},
      ),
      'bed' => ('setBedTemperature', {'temperature': target, 'bedId': index}),
      _ => (
        'setChamberTemperature',
        {'temperature': target, 'chamberId': index},
      ),
    };
  }

  /// The extended state of a `stateList` entry.
  static RepetierPrinterState printerState(Map<String, dynamic> json) {
    double? number(String key) => (json[key] as num?)?.toDouble();
    int? integer(String key) => (json[key] as num?)?.toInt();
    bool? flag(String key) => switch (json[key]) {
      final bool value => value,
      final num value => value != 0,
      _ => null,
    };
    final fans = json['fans'] as List<dynamic>? ?? const [];
    final firmware = json['firmware'] as String?;
    return RepetierPrinterState(
      x: number('x'),
      y: number('y'),
      z: number('z'),
      homed: {
        if (flag('hasXHome') ?? false) RepetierAxis.x,
        if (flag('hasYHome') ?? false) RepetierAxis.y,
        if (flag('hasZHome') ?? false) RepetierAxis.z,
      },
      activeExtruder: integer('activeExtruder'),
      extruderCount: integer('numExtruder'),
      speedFactor: integer('speedMultiply'),
      flowFactor: integer('flowMultiply'),
      fans: [
        for (var i = 0; i < fans.length; i++)
          if (fans[i] case final Map<String, dynamic> fan)
            RepetierFan(
              id: i,
              on: fan['on'] == true,
              speed: (((fan['voltage'] as num?) ?? 0) / 255)
                  .clamp(0, 1)
                  .toDouble(),
            ),
      ],
      layer: integer('layer'),
      maxLayer: integer('maxLayer'),
      powerOn: flag('powerOn'),
      lights: integer('lights'),
      doorOpen: flag('doorOpen'),
      shutdownAfterPrint: flag('shutdownAfterPrint'),
      firmware: firmware == null || firmware.isEmpty ? null : firmware,
    );
  }

  /// Webcams of `getPrinterConfig` (`webcams` list of newer versions, or
  /// the single `webcam` object).
  ///
  /// Repetier serves the streams itself; the configured camera source URLs
  /// are not the client-facing webcam endpoints. Construct those endpoints
  /// from the server address, printer slug and camera position.
  static List<Webcam> webcams(
    Object? config,
    Uri base,
    String slug, {
    String? apiKey,
  }) {
    if (config is! Map<String, dynamic>) return const [];
    final cameras = config['webcams'] is List
        ? config['webcams'] as List
        : [config['webcam']];
    Uri webcamUri(String endpoint, int camIndex) {
      return base.replace(
        path: '/printer/$endpoint/${Uri.encodeComponent(slug)}',
        queryParameters: {
          'cam': '$camIndex',
          if (apiKey != null && apiKey.isNotEmpty) 'apikey': apiKey,
        },
      );
    }

    return [
      for (var index = 0; index < cameras.length; index++)
        if (cameras[index] case final Map<String, dynamic> cam)
          if (_hasWebcamUrl(cam['dynamicUrl']) ||
              _hasWebcamUrl(cam['staticUrl']))
            Webcam(
              name: switch (cam['alias']) {
                final String alias when alias.isNotEmpty => alias,
                _ => 'Webcam ${index + 1}',
              },
              streamUri: _hasWebcamUrl(cam['dynamicUrl'])
                  ? webcamUri('cammjpg', _cameraIndex(cam, index))
                  : null,
              snapshotUri: _hasWebcamUrl(cam['staticUrl'])
                  ? webcamUri('camjpg', _cameraIndex(cam, index))
                  : null,
              rotation: _webcamRotation(cam['orientation']),
            ),
    ];
  }

  /// The `quickCommands` and `buttonCommands` of `getPrinterConfig` that
  /// have G-code.
  static List<RepetierQuickCommand> quickCommands(Object? config) {
    if (config is! Map<String, dynamic>) return const [];
    return [
      for (final key in const ['quickCommands', 'buttonCommands'])
        if (config[key] case final List<dynamic> commands)
          for (final command in commands.whereType<Map<String, dynamic>>())
            if (_text(command, 'command')?.trim() case final gcode?
                when gcode.isNotEmpty)
              RepetierQuickCommand(
                name: _text(command, 'name') ?? gcode.split('\n').first,
                gcode: gcode,
                icon: _text(command, 'icon'),
                whilePrinting: command['visibleWhenPrinting'] == true,
              ),
    ];
  }

  /// Clockwise rotation of a webcam (`orientation` in degrees).
  static int _webcamRotation(Object? orientation) {
    final degrees = orientation is num ? orientation.toInt() % 360 : 0;
    return const {90, 180, 270}.contains(degrees) ? degrees : 0;
  }

  static bool _hasWebcamUrl(Object? value) =>
      value is String && value.trim().isNotEmpty;

  static int _cameraIndex(Map<String, dynamic> camera, int fallback) {
    final position = camera['pos'];
    if (position is num && position.toInt() >= 0) return position.toInt();
    return fallback;
  }

  /// Events after which `watch` asks for the printer list again.
  static const jobEvents = {
    'jobStarted',
    'jobFinished',
    'jobKilled',
    'jobDeactivated',
    'printerListChanged',
    'printerStateChanged',
  };

  /// Whether a WebSocket event list (`callback_id` -1) holds one of the
  /// [jobEvents] for [slug] (or for all printers).
  static bool hasJobEvent(Object? data, String? slug) {
    if (data is! List) return false;
    return data.whereType<Map<String, dynamic>>().any(
      (e) =>
          jobEvents.contains(e['event']) &&
          (e['printer'] == null ||
              e['printer'] == '' ||
              slug == null ||
              e['printer'] == slug),
    );
  }

  /// Status from the `listPrinter` entry and the `stateList` entry of one
  /// printer (`null` if the printer has no state).
  static PrinterStatus status(
    Map<String, dynamic> printer,
    Map<String, dynamic>? state,
  ) {
    final printerState = RepetierParsing.state(printer);
    final active =
        printerState == PrinterState.printing ||
        printerState == PrinterState.paused;
    final done = (printer['done'] as num?)?.toDouble();
    final printTime = (printer['printTime'] as num?)?.toDouble();
    final printed = (printer['printedTimeComp'] as num?)?.toDouble();
    return PrinterStatus(
      printerId: printer['slug'] as String,
      state: printerState,
      fileName: active ? printer['job'] as String? : null,
      progress: active && done != null ? (done / 100).clamp(0, 1) : null,
      printDuration: active && printed != null ? _seconds(printed) : null,
      remaining: active && printTime != null && printed != null
          ? _seconds((printTime - printed).clamp(0, double.infinity))
          : null,
      temperatures: state == null ? const [] : temperatures(state),
    );
  }

  /// Temperatures of a `stateList` entry (`extruder[]`, `heatedBed`,
  /// `heatedBeds[]`, `heatedChambers[]`).
  static List<Temperature> temperatures(Map<String, dynamic> state) {
    Temperature? read(String sensor, Object? value) =>
        value is Map<String, dynamic> && value['tempRead'] is num
        ? Temperature(
            sensor: sensor,
            actual: (value['tempRead'] as num).toDouble(),
            target: (value['tempSet'] as num?)?.toDouble(),
            power: value['output'] is num
                ? ((value['output'] as num) / 255).clamp(0, 1).toDouble()
                : null,
          )
        : null;
    final extruders = state['extruder'] as List<dynamic>? ?? const [];
    final beds = state['heatedBeds'] as List<dynamic>? ?? [state['heatedBed']];
    final chambers = state['heatedChambers'] as List<dynamic>? ?? const [];
    return [
      for (var i = 0; i < extruders.length; i++)
        ?read('extruder$i', extruders[i]),
      for (var i = 0; i < beds.length; i++)
        ?read(i == 0 ? 'bed' : 'bed$i', beds[i]),
      for (var i = 0; i < chambers.length; i++)
        ?read(i == 0 ? 'chamber' : 'chamber$i', chambers[i]),
    ];
  }

  /// A `historyList` entry.
  static RepetierHistoryEntry historyEntry(Map<String, dynamic> json) {
    final start = _unixSeconds(json['startTime']);
    final end = _unixSeconds(json['endTime']);
    final pause = (json['pauseTime'] as num?)?.toDouble();
    final code = (json['status'] as num?)?.toInt() ?? -1;
    final filament = (json['filament'] as num?)?.toDouble();
    final total = start != null && end != null ? end.difference(start) : null;
    final pauseTime = pause == null || pause <= 0 ? null : _seconds(pause);
    String? text(String key) => switch (json[key]) {
      final String value when value.isNotEmpty => value,
      _ => null,
    };
    final computed = (json['computedTime'] as num?)?.toDouble();
    return RepetierHistoryEntry(
      job: PrintJob(
        id: '${json['id']}',
        fileName: json['filename'] as String? ?? '',
        printerId: text('printerSlug'),
        status: historyStatus(code, end: end),
        startedAt: start,
        endedAt: end,
        totalDuration: total,
        printDuration: total == null
            ? null
            : pauseTime == null || pauseTime > total
            ? total
            : total - pauseTime,
        filament: [
          if (filament != null && filament > 0)
            FilamentUsage(lengthMm: filament),
        ],
      ),
      statusCode: code,
      printerName: text('printerName'),
      costs: (json['costs'] as num?)?.toDouble(),
      notes: text('notes'),
      user: text('username'),
      estimatedTime: computed == null || computed <= 0
          ? null
          : _seconds(computed),
      pauseTime: pauseTime,
      hasReport: text('report') != null,
    );
  }

  /// Maps the undocumented `status` code of a history entry; a job
  /// without end time is still running.
  static PrintJobStatus historyStatus(int code, {DateTime? end}) =>
      switch (code) {
        1 => PrintJobStatus.completed,
        2 => PrintJobStatus.cancelled,
        _ when end == null => PrintJobStatus.inProgress,
        _ => PrintJobStatus.unknown,
      };

  /// A `historySummary` entry.
  static RepetierHistorySummary historySummary(Map<String, dynamic> json) {
    int integer(String key) => (json[key] as num?)?.toInt() ?? 0;
    double number(String key) => (json[key] as num?)?.toDouble() ?? 0;
    return RepetierHistorySummary(
      year: integer('year'),
      month: integer('month'),
      jobs: integer('num'),
      finished: integer('finished'),
      aborted: integer('aborted'),
      printTime: _seconds(number('real')),
      estimatedTime: _seconds(number('computed')),
      filamentMm: number('filament'),
      costs: number('costs'),
    );
  }

  static DateTime? _unixSeconds(Object? value) => value is num && value > 0
      ? DateTime.fromMillisecondsSinceEpoch((value * 1000).round(), isUtc: true)
      : null;

  static String? _text(Map<String, dynamic> json, String key) =>
      switch (json[key]) {
        final String value when value.isNotEmpty => value,
        _ => null,
      };

  /// A `listExternalCommands` entry.
  static RepetierExternalCommand externalCommand(Map<String, dynamic> json) =>
      RepetierExternalCommand(
        id: (json['id'] as num).toInt(),
        name: json['name'] as String? ?? '',
        confirm: _text(json, 'confirm'),
      );

  /// A `webCallsList` entry (without URL and POST body).
  static RepetierWebCall webCall(Map<String, dynamic> json) => RepetierWebCall(
    name: json['name'] as String,
    displayName: _text(json, 'show_name'),
    question: _text(json, 'question'),
    icon: _text(json, 'icon'),
    printerId: _text(json, 'slug'),
    showInMenu: json['show_in_menu'] == true,
    position: (json['pos'] as num?)?.toInt(),
  );

  /// A `GPIOGetList` entry.
  static RepetierGpioPin gpioPin(Map<String, dynamic> json) => RepetierGpioPin(
    name: json['name'] as String? ?? '',
    uuid: _text(json, 'uuid'),
    displayName: _text(json, 'display'),
    description: _text(json, 'description'),
    state: json['state'] as bool?,
    printerId: _text(json, 'slug'),
    showInMenu: json['showInMenu'] == true,
    confirm: json['securityQuestion'] == true,
    error: _text(json, 'error'),
  );

  /// The answer of `response`, without the lines up to the id [start]:
  /// Repetier-Server 2.0 ignores the parameter and sends its whole buffer.
  static RepetierConsoleLog consoleLog(Object? json, {int start = 0}) {
    final map = json! as Map<String, dynamic>;
    final lines = (map['lines'] as List<dynamic>? ?? const [])
        .cast<Map<String, dynamic>>();
    return RepetierConsoleLog(
      lines: [
        for (final line in lines)
          if ((line['id'] as num).toInt() case final id when id > start)
            RepetierConsoleLine(
              id: id,
              text: line['text'] as String? ?? '',
              type: (line['type'] as num?)?.toInt() ?? 0,
              time: _consoleTime(_text(line, 'time')),
            ),
      ],
      lastId: (map['lastid'] as num?)?.toInt() ?? 0,
    );
  }

  static final _timeOfDay = RegExp(r'\d{1,2}:\d{2}:\d{2}');

  /// The time of day in `19:55:50` (1.4) or `Recv:19:55:50.168` (2.0).
  static String? _consoleTime(String? value) =>
      value == null ? null : _timeOfDay.firstMatch(value)?.group(0) ?? value;

  static Duration _seconds(num value) =>
      Duration(milliseconds: (value * 1000).round());

  static DateTime? _millis(Object? value) => value is num
      ? DateTime.fromMillisecondsSinceEpoch(value.toInt(), isUtc: true)
      : null;
}
