/// Result of `server/webcams/test`: the webcam URLs as Moonraker resolves
/// them and whether the snapshot could be loaded.
final class MoonrakerWebcamTest {
  /// Creates a test result.
  const new({
    required this.name,
    required this.snapshotReachable,
    this.streamUri,
    this.snapshotUri,
  });

  /// Name of the tested webcam.
  final String name;

  /// Whether Moonraker could load the snapshot (only checked for HTTP).
  final bool snapshotReachable;

  /// Stream URL as resolved by Moonraker.
  final Uri? streamUri;

  /// Snapshot URL as resolved by Moonraker.
  final Uri? snapshotUri;

  @override
  String toString() =>
      'MoonrakerWebcamTest($name, reachable: $snapshotReachable)';
}
