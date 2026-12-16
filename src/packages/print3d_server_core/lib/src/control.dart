import 'dart:typed_data';

import 'package:print3d_server_core/src/enums.dart';
import 'package:print3d_server_core/src/exceptions.dart';
import 'package:print3d_server_core/src/models.dart';
import 'package:print3d_server_core/src/print_server_client.dart';

/// How the stream of a [Webcam] is served, which decides how an app
/// shows it. The values follow the services known to Moonraker frontends.
enum WebcamService {
  /// MJPEG stream (mjpg-streamer, crowsnest, OctoPrint's classic webcam).
  mjpegStreamer,

  /// MJPEG shown by reloading snapshots at the target frame rate.
  mjpegStreamerAdaptive,

  /// MJPEG stream of UV4L.
  uv4lMjpeg,

  /// Video stream of an IP camera, played as a video URL.
  ipStream,

  /// WebRTC of camera-streamer.
  webrtcCameraStreamer,

  /// WebRTC of go2rtc.
  webrtcGo2rtc,

  /// WebRTC of MediaMTX.
  webrtcMediaMtx,

  /// WebRTC of a Janus gateway.
  webrtcJanus,

  /// HLS stream.
  hlsStream,

  /// Raw H.264 over a WebSocket, shown with jMuxer.
  jmuxerStream,

  /// A web page to embed.
  iframe,

  /// Not reported by the server; apps usually treat the stream as MJPEG.
  unknown;

  /// Whether the stream is MJPEG (including snapshot reloading).
  bool get isMjpeg => switch (this) {
    mjpegStreamer || mjpegStreamerAdaptive || uv4lMjpeg => true,
    _ => false,
  };

  /// Whether the stream needs a WebRTC client.
  bool get isWebrtc => switch (this) {
    webrtcCameraStreamer ||
    webrtcGo2rtc ||
    webrtcMediaMtx ||
    webrtcJanus => true,
    _ => false,
  };
}

/// A webcam of a printer or server (capability `webcam`).
final class Webcam {
  /// Creates a webcam entry.
  ///
  /// [rotation] is 0, 90, 180 or 270.
  const new({
    required this.name,
    this.streamUri,
    this.snapshotUri,
    this.id,
    this.service = WebcamService.unknown,
    this.rotation = 0,
    this.flipHorizontal = false,
    this.flipVertical = false,
    this.targetFps,
    this.aspectRatio,
  });

  /// Display name.
  final String name;

  /// MJPEG or other live stream, resolved against the server URI.
  final Uri? streamUri;

  /// Single image, resolved against the server URI.
  final Uri? snapshotUri;

  /// Stable id of the webcam on the server, if it has one.
  final String? id;

  /// How [streamUri] is served.
  final WebcamService service;

  /// Clockwise rotation in degrees to apply to the image: 0, 90, 180 or
  /// 270.
  final int rotation;

  /// Whether the image is to be mirrored horizontally.
  final bool flipHorizontal;

  /// Whether the image is to be mirrored vertically.
  final bool flipVertical;

  /// Frame rate the stream is meant to be shown with, if known.
  final int? targetFps;

  /// Width divided by height of the image, for example 4 / 3, if known.
  final double? aspectRatio;

  @override
  String toString() => 'Webcam($name)';
}

/// Optional printer control, implemented by connectors that support it.
///
/// Read-only users never need this interface. Check both the type and the
/// capability before use:
///
/// ```dart
/// if (client case final PrintServerControl control
///     when client.capabilities.contains(PrintServerCapability.control)) {
///   await control.pause();
/// }
/// ```
///
/// Calls throw [PrintServerException]; a call whose capability is missing
/// throws [PrintServerException.unsupported]. These calls change the state
/// of a real machine: apps should ask the user before calling them.
abstract interface class PrintServerControl implements PrintServerClient {
  /// Starts printing [file], a file from `files()`.
  Future<void> startPrint(RemoteFile file);

  /// Pauses the running print.
  Future<void> pause({String? printerId});

  /// Resumes a paused print.
  Future<void> resume({String? printerId});

  /// Cancels the running print.
  Future<void> cancel({String? printerId});

  /// Uploads a G-code file as [path] (folders separated by `/`) and
  /// optionally starts printing it.
  Future<RemoteFile> upload(
    String path,
    Uint8List bytes, {
    String? printerId,
    bool startPrint = false,
  });

  /// Uploads [length] bytes read once from [content] as [path], without
  /// keeping the whole file in memory (where the server allows it), and
  /// optionally starts printing it.
  ///
  /// [onProgress] is called with the bytes handed to the connection so far.
  /// Completing [cancel] aborts the upload with a [PrintServerException] of
  /// kind `unreachable`. A stream cannot be read twice, so the upload is
  /// not repeated after a token refresh or a failure.
  Future<RemoteFile> uploadStream(
    String path,
    Stream<List<int>> content, {
    required int length,
    String? printerId,
    bool startPrint = false,
    UploadProgress? onProgress,
    Future<void>? cancel,
  });

  /// Sends G-code lines to the printer.
  Future<void> sendGcode(String gcode, {String? printerId});

  /// Sets the target temperature of [heater] in °C (0 turns it off).
  ///
  /// [heater] is a sensor name as reported in `PrinterStatus.temperatures`.
  Future<void> setTemperature(
    String heater,
    double target, {
    String? printerId,
  });

  /// Sets the part cooling fan to [speed] (0 to 1).
  Future<void> setFanSpeed(double speed, {String? printerId});

  /// Webcams of the server or printer (capability `webcam`).
  Future<List<Webcam>> webcams({String? printerId});
}

/// Reports [sent] of [total] bytes of an upload.
typedef UploadProgress = void Function(int sent, int total);

/// Passes [content] through and reports the bytes read so far to
/// [onProgress]; throws an [ArgumentError] for a negative [total].
Stream<List<int>> trackUploadProgress(
  Stream<List<int>> content,
  int total,
  UploadProgress? onProgress,
) {
  if (total < 0) throw ArgumentError.value(total, 'length', 'is negative');
  if (onProgress == null) return content;
  var sent = 0;
  return content.map((chunk) {
    sent += chunk.length;
    onProgress(sent, total);
    return chunk;
  });
}

/// Reads [length] bytes of [content] into memory, for servers that need the
/// whole body at once. Throws an [ArgumentError] if [content] is longer.
Future<Uint8List> readUploadContent(
  Stream<List<int>> content,
  int length,
) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in content) {
    builder.add(chunk);
    if (builder.length > length) {
      throw ArgumentError.value(length, 'length', 'is shorter than content');
    }
  }
  return builder.takeBytes();
}

/// Checks [speed] and converts it to the G-code range 0 to 255.
int fanSpeedToPwm(double speed) {
  if (speed.isNaN || speed < 0 || speed > 1) {
    throw ArgumentError.value(speed, 'speed', 'must be between 0 and 1');
  }
  return (speed * 255).round();
}

/// Checks that a target temperature is a usable number of °C.
void checkTargetTemperature(double target) {
  if (target.isNaN || target < 0 || target > 500) {
    throw ArgumentError.value(target, 'target', 'must be between 0 and 500');
  }
}

/// Resolves a webcam URL of a server response against [base]; `null` for
/// missing or empty values.
Uri? resolveWebcamUri(Uri base, Object? value) {
  if (value is! String || value.trim().isEmpty) return null;
  final uri = Uri.tryParse(value.trim());
  return uri == null ? null : base.resolveUri(uri);
}

/// Parses an aspect ratio written as `W:H` (for example `16:9`), or `null`
/// if [value] is not one.
double? parseAspectRatio(Object? value) {
  if (value is! String) return null;
  final parts = value.split(':');
  if (parts.length != 2) return null;
  final width = double.tryParse(parts[0].trim());
  final height = double.tryParse(parts[1].trim());
  if (width == null || height == null || width <= 0 || height <= 0) {
    return null;
  }
  return width / height;
}

/// Throws [PrintServerException.unsupported] for [capability] unless
/// [capabilities] contains it.
void requireCapability(
  Set<PrintServerCapability> capabilities,
  PrintServerCapability capability,
) {
  if (!capabilities.contains(capability)) {
    throw PrintServerException.unsupported(capability);
  }
}
