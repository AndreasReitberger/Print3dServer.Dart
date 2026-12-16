import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_contract/print3d_server_contract.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_moonraker/print3d_server_moonraker.dart';
import 'package:test/test.dart';

void main() {
  final connection = ServerConnection(
    id: 'voron',
    type: PrintServerType.moonraker,
    name: 'Voron 2.4',
    baseUri: Uri.parse('http://printer.local/moonraker/'),
  );
  late List<http.Request> requests;
  late http.Response Function(http.Request request) answer;

  http.Response json(Object? result, [int status = 200]) => http.Response(
    jsonEncode(status == 200 ? {'result': result} : {'error': result}),
    status,
    headers: {'content-type': 'application/json'},
  );

  setUp(() {
    requests = [];
    answer = (_) => json({'action': 'ok'});
  });

  MoonrakerClient client() => MoonrakerClient(
    connection,
    PrintServerCredentials.none,
    httpClient: MockClient((request) async {
      requests.add(request);
      return answer(request);
    }),
  );

  const file = RemoteFile(path: 'parts/my bracket.gcode', name: 'x');

  test('lists a folder without hidden folders', () async {
    answer = (_) => json({
      'dirs': [
        {'dirname': 'brackets', 'modified': 1700000000.5, 'size': 4096},
        {'dirname': '.thumbs', 'modified': 1700000000, 'size': 4096},
      ],
      'files': [
        {
          'filename': 'clip.gcode',
          'modified': 1700000100.0,
          'size': 1234,
          'permissions': 'rw',
        },
      ],
      'disk_usage': {'total': 1000, 'used': 400, 'free': 600},
      'root_info': {'name': 'gcodes', 'permissions': 'rw'},
    });
    final dir = await client().directory('/parts/');
    expect(requests.single.url.path, '/moonraker/server/files/directory');
    expect(requests.single.url.queryParameters, {'path': 'gcodes/parts'});
    expect(dir.path, 'parts');
    expect(dir.folders.map((f) => f.path), ['parts/brackets']);
    expect(dir.folders.single.modified, isNotNull);
    final clip = dir.files.single;
    expect(clip.path, 'parts/clip.gcode');
    expect(clip.name, 'clip.gcode');
    expect(clip.group, 'parts');
    expect(clip.size, 1234);
    expect(dir.diskUsage!.free, 600);
  });

  test('lists the root', () async {
    answer = (_) => json({'dirs': <Object>[], 'files': <Object>[]});
    final dir = await client().directory();
    expect(requests.single.url.queryParameters, {'path': 'gcodes'});
    expect(dir.path, '');
    expect(dir.folders, isEmpty);
    expect(dir.diskUsage, isNull);
  });

  test('creates, deletes, moves and copies', () async {
    final moonraker = client();
    await moonraker.createDirectory('parts/new');
    await moonraker.deleteDirectory('parts/old', force: true);
    await moonraker.deleteFile(file);
    await moonraker.move('parts/a.gcode', 'archive/a.gcode');
    await moonraker.copy('parts/b.gcode', 'parts/b copy.gcode');
    expect(requests.map((r) => '${r.method} ${r.url.path}'), [
      'POST /moonraker/server/files/directory',
      'DELETE /moonraker/server/files/directory',
      'DELETE /moonraker/server/files/gcodes/parts/my%20bracket.gcode',
      'POST /moonraker/server/files/move',
      'POST /moonraker/server/files/copy',
    ]);
    expect(jsonDecode(requests[0].body), {'path': 'gcodes/parts/new'});
    expect(requests[1].url.queryParameters, {
      'path': 'gcodes/parts/old',
      'force': 'true',
    });
    expect(jsonDecode(requests[3].body), {
      'source': 'gcodes/parts/a.gcode',
      'dest': 'gcodes/archive/a.gcode',
    });
    expect(jsonDecode(requests[4].body), {
      'source': 'gcodes/parts/b.gcode',
      'dest': 'gcodes/parts/b copy.gcode',
    });
  });

  test('rejects paths that leave the gcodes root', () {
    final moonraker = client();
    expect(() => moonraker.createDirectory('../config'), throwsArgumentError);
    expect(() => moonraker.deleteDirectory(''), throwsArgumentError);
    expect(
      () => moonraker.move('parts/a.gcode', 'parts/../../x'),
      throwsArgumentError,
    );
    expect(
      () => moonraker.thumbnailBytes(
        const Thumbnail(width: 1, height: 1, path: 'server/files/config/x'),
      ),
      throwsArgumentError,
    );
    expect(requests, isEmpty);
  });

  test('maps a refused move to conflict', () async {
    answer = (_) => json({'code': 409, 'message': 'File in use'}, 409);
    await expectLater(
      client().move('parts/a.gcode', 'b.gcode'),
      throwsA(isPrintServerException(PrintServerErrorKind.conflict)),
    );
  });

  test('scans metadata again', () async {
    answer = (_) => json({
      'estimated_time': 3600,
      'slicer': 'OrcaSlicer',
      'thumbnails': [
        {'width': 300, 'height': 300, 'relative_path': '.thumbs/b.png'},
      ],
    });
    final metadata = await client().metascan(file);
    expect(requests.single.method, 'POST');
    expect(requests.single.url.queryParameters, {
      'filename': 'parts/my bracket.gcode',
    });
    expect(metadata.slicer, 'OrcaSlicer');
    expect(
      metadata.thumbnails.single.path,
      'server/files/gcodes/parts/.thumbs/b.png',
    );
  });

  test('lists thumbnails and downloads their bytes', () async {
    answer = (request) => request.url.path.endsWith('/thumbnails')
        ? json([
            {
              'width': 300,
              'height': 300,
              'size': 3,
              'thumbnail_path': 'parts/.thumbs/my bracket.png',
            },
            {
              'width': 32,
              'height': 32,
              'size': 3,
              'thumbnail_path': 'parts/.thumbs/my bracket-32x32.png',
            },
          ])
        : http.Response.bytes([1, 2, 3], 200);
    final moonraker = client();
    final thumbnails = await moonraker.thumbnails(file);
    expect(thumbnails.map((t) => t.width), [32, 300]);
    final bytes = await moonraker.thumbnailBytes(thumbnails.last);
    expect(bytes, [1, 2, 3]);
    expect(
      requests.last.url.path,
      '/moonraker/server/files/gcodes/parts/.thumbs/my%20bracket.png',
    );
  });

  test('returns embedded thumbnail bytes without a request', () async {
    final bytes = await client().thumbnailBytes(
      Thumbnail(width: 1, height: 1, bytes: Uint8List.fromList([9])),
    );
    expect(bytes, [9]);
    expect(requests, isEmpty);
  });
}
