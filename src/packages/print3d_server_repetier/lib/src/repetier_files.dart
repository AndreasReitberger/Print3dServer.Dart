/// Storage space of a Repetier-Server (`freeSpace`), in bytes as reported
/// by the server.
final class RepetierDiskSpace {
  /// Creates storage values.
  const new({
    required this.available,
    required this.capacity,
    required this.free,
  });

  /// Space the server may still use (free space minus the reserve).
  final int available;

  /// Capacity of the storage.
  final int capacity;

  /// Free space of the storage.
  final int free;

  /// Used space (capacity minus available space).
  int get used => capacity - available;

  @override
  String toString() =>
      'RepetierDiskSpace(available: $available, capacity: $capacity)';
}

/// Sizes of the server-rendered model images (`dyn/render_image`).
enum RepetierImageSize {
  /// Small preview (`t=s`).
  small('s'),

  /// Medium preview (`t=m`).
  medium('m'),

  /// Large preview (`t=l`).
  large('l');

  new(this.code);

  /// Value of the `t` query parameter.
  final String code;
}
