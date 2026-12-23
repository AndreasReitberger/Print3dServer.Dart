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

/// What changed a file or folder (`notify_filelist_changed`).
enum MoonrakerFileListAction {
  /// A file was created, uploaded or copied.
  createFile,

  /// A folder was created or copied.
  createDir,

  /// A file was deleted.
  deleteFile,

  /// A folder was deleted with everything in it.
  deleteDir,

  /// A file was moved or renamed.
  moveFile,

  /// A folder was moved or renamed.
  moveDir,

  /// A file was changed.
  modifyFile,

  /// The location of a root folder on disk changed.
  rootUpdate,

  /// An action this package does not know.
  unknown;

  /// The action of Moonraker's [value].
  static MoonrakerFileListAction parse(Object? value) => switch (value) {
    'create_file' => createFile,
    'create_dir' => createDir,
    'delete_file' => deleteFile,
    'delete_dir' => deleteDir,
    'move_file' => moveFile,
    'move_dir' => moveDir,
    'modify_file' => modifyFile,
    'root_update' => rootUpdate,
    _ => unknown,
  };
}

/// A change of the file list (`notify_filelist_changed`). Moonraker
/// bundles changes: deleting or moving a folder sends one change for the
/// folder, none for its content.
final class MoonrakerFileListChange {
  /// Creates a change.
  const new({
    required this.action,
    required this.root,
    required this.path,
    this.sourceRoot,
    this.sourcePath,
    this.size,
    this.modified,
  });

  /// Reads the first parameter of the notification.
  factory fromJson(Map<String, dynamic> json) {
    final item = json['item'] as Map<String, dynamic>? ?? const {};
    final source = json['source_item'] as Map<String, dynamic>?;
    final modified = item['modified'];
    return MoonrakerFileListChange(
      action: MoonrakerFileListAction.parse(json['action']),
      root: item['root'] as String? ?? '',
      path: item['path'] as String? ?? '',
      sourceRoot: source?['root'] as String?,
      sourcePath: source?['path'] as String?,
      size: (item['size'] as num?)?.toInt(),
      modified: modified is num
          ? DateTime.fromMillisecondsSinceEpoch(
              (modified * 1000).round(),
              isUtc: true,
            )
          : null,
    );
  }

  /// What happened.
  final MoonrakerFileListAction action;

  /// The root of the changed item, e.g. `gcodes`.
  final String root;

  /// The changed item (the target of a move), relative to [root].
  final String path;

  /// The root of a moved item before the move.
  final String? sourceRoot;

  /// A moved item before the move, relative to [sourceRoot].
  final String? sourcePath;

  /// Size of the item in bytes, if reported.
  final int? size;

  /// Last change of the item, if reported.
  final DateTime? modified;

  /// Whether the change touches the `gcodes` root, before or after a move.
  bool get touchesGcodes => root == 'gcodes' || sourceRoot == 'gcodes';

  @override
  String toString() => 'MoonrakerFileListChange(${action.name}, $root/$path)';
}
