import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_prusalink/print3d_server_prusalink.dart';
import 'package:test/test.dart';

void main() {
  /// A client with a short timeout for a server that answers late.
  PrusaLinkClient client() => PrusaLinkClient(
    ServerConnection(
      id: 'slow',
      type: PrintServerType.prusaLink,
      name: 'Slow',
      baseUri: Uri.parse('http://slow.example/'),
    ),
    PrintServerCredentials.none,
    timeout: const Duration(milliseconds: 200),
    httpClient: MockClient((request) async {
      if (request.method == 'PUT') {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      return http.Response(
        jsonEncode({
          'job': {'id': 1},
          'storage_list': [
            {'path': '/usb/', 'read_only': false, 'available': true},
          ],
        }),
        200,
      );
    }),
  );

  test('an upload may take longer than the request timeout', () async {
    final file = await client().upload('clip.gcode', Uint8List(4));
    expect(file.name, startsWith('clip'));
  });

  test('other requests keep the timeout', () {
    expect(
      client().pause(),
      throwsA(
        isA<PrintServerException>().having(
          (e) => e.kind,
          'kind',
          PrintServerErrorKind.timeout,
        ),
      ),
    );
  });
}
