import 'dart:convert';
import 'dart:typed_data';

Stream<Uint8List> mjpegFrames(
  Stream<List<int>> chunks, {
  required String boundary,
  int maxFrameBytes = 10 * 1024 * 1024,
}) async* {
  if (boundary.isEmpty) throw const FormatException('Missing MJPEG boundary');

  final delimiters = [
    ascii.encode('\r\n--$boundary'),
    if (boundary.startsWith('--')) ascii.encode('\r\n$boundary'),
  ];
  final separator = const [13, 10, 13, 10];
  final buffer = <int>[];
  int? frameLength;
  var headersRead = false;
  const maxHeaderBytes = 64 * 1024;

  await for (final chunk in chunks) {
    buffer.addAll(chunk);
    while (true) {
      if (!headersRead) {
        final headerEnd = _indexOf(buffer, separator);
        if (headerEnd < 0) {
          if (buffer.length > maxHeaderBytes) {
            throw const FormatException('MJPEG part headers are too large');
          }
          break;
        }

        final headers = latin1.decode(buffer.sublist(0, headerEnd));
        final contentLength = RegExp(
          r'(?:^|\r\n)content-length\s*:\s*(\d+)',
          caseSensitive: false,
        ).firstMatch(headers);
        frameLength = contentLength == null
            ? null
            : int.tryParse(contentLength.group(1)!);
        if (contentLength != null &&
            (frameLength == null ||
                frameLength <= 0 ||
                frameLength > maxFrameBytes)) {
          throw const FormatException('Invalid MJPEG frame length');
        }
        buffer.removeRange(0, headerEnd + separator.length);
        headersRead = true;
      }

      if (frameLength case final length?) {
        if (buffer.length < length) break;
        final frame = Uint8List.fromList(buffer.sublist(0, length));
        buffer.removeRange(0, length);
        frameLength = null;
        headersRead = false;
        yield frame;
      } else {
        final matches = [
          for (final delimiter in delimiters)
            (index: _indexOf(buffer, delimiter), delimiter: delimiter),
        ].where((match) => match.index >= 0);
        final match = matches.isEmpty
            ? null
            : matches.reduce(
                (first, next) => first.index <= next.index ? first : next,
              );
        final frameEnd = match?.index ?? -1;
        if (frameEnd < 0) {
          if (buffer.length > maxFrameBytes + delimiters.first.length) {
            throw const FormatException('MJPEG frame exceeds the size limit');
          }
          break;
        }
        if (frameEnd > maxFrameBytes) {
          throw const FormatException('MJPEG frame exceeds the size limit');
        }
        final frame = Uint8List.fromList(buffer.sublist(0, frameEnd));
        buffer.removeRange(0, frameEnd + match!.delimiter.length);
        headersRead = false;
        yield frame;
      }
    }
  }

  if (frameLength != null && buffer.length < frameLength) {
    throw const FormatException('Truncated MJPEG frame');
  }
}

int _indexOf(List<int> source, List<int> target) {
  if (target.isEmpty || source.length < target.length) return -1;
  for (var start = 0; start <= source.length - target.length; start++) {
    var match = true;
    for (var offset = 0; offset < target.length; offset++) {
      if (source[start + offset] != target[offset]) {
        match = false;
        break;
      }
    }
    if (match) return start;
  }
  return -1;
}
