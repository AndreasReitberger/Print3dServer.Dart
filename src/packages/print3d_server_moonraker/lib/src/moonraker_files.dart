import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_moonraker/src/moonraker_parsing.dart';

/// A folder of the `gcodes` root.
final class MoonrakerFolder {
  /// Creates a folder entry.
  const new({required this.path, required this.name, this.modified});

  /// Path relative to the `gcodes` root, for example `parts/brackets`.
  final String path;

  /// Folder name.
  final String name;

  /// Last modification time.
  final DateTime? modified;

  @override
  String toString() => 'MoonrakerFolder($path)';
}

/// Disk usage of the storage that holds a root.
final class MoonrakerDiskUsage {
  /// Creates disk usage values in bytes.
  const new({required this.total, required this.used, required this.free});

  /// Capacity in bytes.
  final int total;

  /// Used bytes.
  final int used;

  /// Free bytes.
  final int free;
}

/// Content of one folder of the `gcodes` root (not recursive).
final class MoonrakerDirectory {
  /// Creates a directory listing.
  const new({
    required this.path,
    required this.folders,
    required this.files,
    this.diskUsage,
  });

  /// Reads `server/files/directory` for [path] (relative to `gcodes`).
  factory fromJson(Map<String, dynamic> json, String path) {
    final prefix = path.isEmpty ? '' : '$path/';
    final dirs = (json['dirs'] as List<dynamic>? ?? const [])
        .cast<Map<String, dynamic>>();
    final files = (json['files'] as List<dynamic>? ?? const [])
        .cast<Map<String, dynamic>>();
    final disk = json['disk_usage'] as Map<String, dynamic>?;
    return MoonrakerDirectory(
      path: path,
      folders: List.unmodifiable([
        for (final d in dirs)
          if (!(d['dirname'] as String).startsWith('.'))
            MoonrakerFolder(
              path: '$prefix${d['dirname']}',
              name: d['dirname'] as String,
              modified: MoonrakerParsing.unixDate(d['modified']),
            ),
      ]),
      files: List.unmodifiable([
        for (final f in files)
          MoonrakerParsing.file({...f, 'path': '$prefix${f['filename']}'}),
      ]),
      diskUsage: disk == null
          ? null
          : MoonrakerDiskUsage(
              total: (disk['total'] as num).toInt(),
              used: (disk['used'] as num).toInt(),
              free: (disk['free'] as num).toInt(),
            ),
    );
  }

  /// Path relative to the `gcodes` root; empty for the root itself.
  final String path;

  /// Sub folders, without hidden ones (for example `.thumbs`).
  final List<MoonrakerFolder> folders;

  /// Files in this folder (all extensions).
  final List<RemoteFile> files;

  /// Disk usage, if reported.
  final MoonrakerDiskUsage? diskUsage;
}

/// Checks a path relative to the `gcodes` root and removes surrounding
/// slashes. Throws an [ArgumentError] for empty segments, `.` or `..`.
String gcodesPath(String path, {bool allowRoot = false}) {
  final trimmed = path.trim().replaceAll(RegExp(r'^/+|/+$'), '');
  if (trimmed.isEmpty) {
    if (allowRoot) return '';
    throw ArgumentError.value(path, 'path', 'must not be empty');
  }
  for (final segment in trimmed.split('/')) {
    if (segment.isEmpty || segment == '.' || segment == '..') {
      throw ArgumentError.value(path, 'path', 'is not a valid path');
    }
  }
  return trimmed;
}
