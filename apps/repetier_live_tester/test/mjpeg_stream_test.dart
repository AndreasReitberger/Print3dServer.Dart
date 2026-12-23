import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:repetier_live_tester/src/mjpeg_stream.dart';

void main() {
  test('decodes content-length frames split across network chunks', () async {
    final first = [0xff, 0xd8, 0x01, 0xff];
    final second = [0xff, 0xd8, 0x02, 0xff];
    final body = [
      ..._headers('frame', first.length),
      ...first,
      ..._headers('frame', second.length),
      ...second,
      ...ascii.encode('\r\n--frame--\r\n'),
    ];

    final frames = await mjpegFrames(
      Stream<List<int>>.fromIterable(_split(body, 3)),
      boundary: 'frame',
    ).toList();

    expect(frames.map((frame) => frame.toList()).toList(), [first, second]);
  });

  test('uses the multipart boundary when content length is absent', () async {
    final body = [
      ...ascii.encode('----frame\r\nContent-Type: image/jpeg\r\n\r\n'),
      0xff,
      0xd8,
      0x01,
      ...ascii.encode('\r\n----frame\r\nContent-Type: image/jpeg\r\n\r\n'),
      0xff,
      0xd8,
      0x02,
      ...ascii.encode('\r\n----frame--\r\n'),
    ];

    final frames = await mjpegFrames(
      Stream<List<int>>.fromIterable(_split(body, 5)),
      boundary: '--frame',
    ).toList();

    expect(frames.map((frame) => frame.toList()).toList(), [
      [0xff, 0xd8, 0x01],
      [0xff, 0xd8, 0x02],
    ]);
  });

  test('rejects frames over the configured size limit', () async {
    final body = [..._headers('frame', 5), 1, 2, 3, 4, 5];

    await expectLater(
      mjpegFrames(Stream.value(body), boundary: 'frame', maxFrameBytes: 4),
      emitsError(isA<FormatException>()),
    );
  });
}

List<int> _headers(String boundary, int length) => [
  ...ascii.encode(
    '--$boundary\r\nContent-Type: image/jpeg\r\nContent-Length: $length\r\n\r\n',
  ),
];

Iterable<Uint8List> _split(List<int> bytes, int size) sync* {
  for (var start = 0; start < bytes.length; start += size) {
    final end = (start + size).clamp(0, bytes.length);
    yield Uint8List.fromList(bytes.sublist(start, end));
  }
}
