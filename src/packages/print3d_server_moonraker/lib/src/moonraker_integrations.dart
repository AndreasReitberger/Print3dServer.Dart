/// Frontend that stored a [MoonrakerTemperaturePreset] in Moonraker's
/// database.
enum MoonrakerPresetSource {
  /// Mainsail (namespace `mainsail`, key `presets`).
  mainsail,

  /// Fluidd (namespace `fluidd`, key `uiSettings.dashboard.tempPresets`).
  fluidd,
}

/// A temperature preset created in Mainsail or Fluidd, for example `PLA`.
final class MoonrakerTemperaturePreset {
  /// Creates a preset.
  const new({
    required this.id,
    required this.name,
    required this.source,
    this.targets = const {},
    this.gcode,
  });

  /// Parses a preset entry; [id] is the Mainsail map key, Fluidd stores it
  /// in the entry.
  factory fromJson(
    Map<String, dynamic> json,
    MoonrakerPresetSource source, {
    String? id,
  }) {
    final values = json['values'];
    final gcode = json['gcode'];
    return MoonrakerTemperaturePreset(
      id: id ?? '${json['id']}',
      name: json['name'] as String? ?? '',
      source: source,
      targets: Map.unmodifiable({
        if (values is Map<String, dynamic>)
          for (final MapEntry(:key, :value) in values.entries)
            if (value is Map<String, dynamic> &&
                (value['bool'] ?? value['active']) == true &&
                value['value'] is num)
              key: (value['value'] as num).toDouble(),
      }),
      gcode: gcode is String && gcode.trim().isNotEmpty ? gcode : null,
    );
  }

  /// Id of the preset in the frontend.
  final String id;

  /// Display name.
  final String name;

  /// Frontend the preset belongs to.
  final MoonrakerPresetSource source;

  /// Target temperature in °C per active heater (Klipper object name, for
  /// example `extruder`, `heater_bed` or `heater_generic chamber`).
  final Map<String, double> targets;

  /// G-code the frontend runs after setting the temperatures.
  final String? gcode;

  @override
  String toString() => 'MoonrakerTemperaturePreset($name)';
}

/// State of Moonraker's Spoolman integration.
final class MoonrakerSpoolmanStatus {
  /// Creates a status.
  const new({
    required this.connected,
    this.activeSpoolId,
    this.pendingReports = 0,
  });

  /// Parses `server/spoolman/status`.
  factory fromJson(Map<String, dynamic> json) => MoonrakerSpoolmanStatus(
    connected: json['spoolman_connected'] == true,
    activeSpoolId: (json['spool_id'] as num?)?.toInt(),
    pendingReports: (json['pending_reports'] as List<dynamic>?)?.length ?? 0,
  );

  /// Whether Moonraker is connected to the Spoolman server.
  final bool connected;

  /// Spool whose usage is tracked, `null` if tracking is off.
  final int? activeSpoolId;

  /// Usage reports not yet sent to Spoolman.
  final int pendingReports;
}

/// A filament spool of Spoolman (subset of its `/v1/spool` model).
final class MoonrakerSpool {
  /// Creates a spool.
  const new({
    required this.id,
    this.filamentName,
    this.vendor,
    this.material,
    this.colorHex,
    this.diameterMm,
    this.remainingWeightG,
    this.usedWeightG,
    this.remainingLengthMm,
    this.archived = false,
  });

  /// Parses a Spoolman spool.
  factory fromJson(Map<String, dynamic> json) {
    final filament = json['filament'] is Map<String, dynamic>
        ? json['filament'] as Map<String, dynamic>
        : const <String, dynamic>{};
    final vendor = filament['vendor'];
    return MoonrakerSpool(
      id: (json['id'] as num).toInt(),
      filamentName: filament['name'] as String?,
      vendor: vendor is Map<String, dynamic> ? vendor['name'] as String? : null,
      material: filament['material'] as String?,
      colorHex: filament['color_hex'] as String?,
      diameterMm: (filament['diameter'] as num?)?.toDouble(),
      remainingWeightG: (json['remaining_weight'] as num?)?.toDouble(),
      usedWeightG: (json['used_weight'] as num?)?.toDouble(),
      remainingLengthMm: (json['remaining_length'] as num?)?.toDouble(),
      archived: json['archived'] == true,
    );
  }

  /// Spoolman spool id.
  final int id;

  /// Filament name, for example `Reactor Red`.
  final String? filamentName;

  /// Filament vendor.
  final String? vendor;

  /// Material, for example `PLA`.
  final String? material;

  /// Colour as hex without `#`, for example `BD0B0B`.
  final String? colorHex;

  /// Filament diameter in mm.
  final double? diameterMm;

  /// Remaining filament in g.
  final double? remainingWeightG;

  /// Used filament in g.
  final double? usedWeightG;

  /// Remaining filament in mm.
  final double? remainingLengthMm;

  /// Whether the spool is archived.
  final bool archived;

  @override
  String toString() => 'MoonrakerSpool($id, $filamentName)';
}

/// An announcement of Moonraker (news of Moonraker, Klipper or frontends).
final class MoonrakerAnnouncement {
  /// Creates an announcement.
  const new({
    required this.id,
    required this.title,
    this.description,
    this.url,
    this.highPriority = false,
    this.date,
    this.dismissed = false,
    this.feed,
  });

  /// Parses an announcement entry.
  factory fromJson(Map<String, dynamic> json) {
    final url = json['url'];
    final date = json['date'];
    return MoonrakerAnnouncement(
      id: '${json['entry_id']}',
      title: json['title'] as String? ?? '',
      description: json['description'] as String?,
      url: url is String ? Uri.tryParse(url) : null,
      highPriority: json['priority'] == 'high',
      date: date is num
          ? DateTime.fromMillisecondsSinceEpoch(
              (date * 1000).round(),
              isUtc: true,
            )
          : null,
      dismissed: json['dismissed'] == true,
      feed: json['feed'] as String?,
    );
  }

  /// Entry id, for example `arksine/moonlight/issue/3`.
  final String id;

  /// Title.
  final String title;

  /// Text (Markdown links allowed).
  final String? description;

  /// Page with details.
  final Uri? url;

  /// Whether the announcement is marked as important.
  final bool highPriority;

  /// Publication date.
  final DateTime? date;

  /// Whether the user dismissed it.
  final bool dismissed;

  /// Feed the announcement came from.
  final String? feed;

  @override
  String toString() => 'MoonrakerAnnouncement($id)';
}
