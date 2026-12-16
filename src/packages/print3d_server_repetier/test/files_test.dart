import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_repetier/print3d_server_repetier.dart';
import 'package:test/test.dart';

void main() {
  final connection = ServerConnection(
    id: 'farm',
    type: PrintServerType.repetier,
    name: 'Print farm',
    baseUri: Uri.parse('http://farm.example:3344/'),
  );
  const bracket = RemoteFile(
    path: 'parts/bracket',
    name: 'bracket',
    printerId: 'mk3',
    group: 'parts',
    serverId: '12',
  );
  late List<http.Request> requests;
  late Map<String, Object?> answer;

  setUp(() {
    requests = [];
    answer = {'ok': true};
  });

  RepetierClient client() => RepetierClient(
    connection,
    const PrintServerCredentials(apiKey: 'fake-api-key'),
    httpClient: MockClient((request) async {
      requests.add(request);
      if (request.url.path == '/printer/list') {
        return http.Response(
          jsonEncode({
            'data': [
              {'slug': 'mk3', 'name': 'MK3', 'online': 1},
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.path.startsWith('/printer/model/') ||
          request.url.path == '/dyn/render_image') {
        return http.Response.bytes(
          [1, 2, 3],
          200,
          headers: {'content-type': 'application/octet-stream'},
        );
      }
      return http.Response(
        jsonEncode(answer),
        200,
        headers: {'content-type': 'application/json'},
      );
    }),
  );

  /// Action and decoded data of the POST requests to the printer API.
  List<List<Object?>> commands() => [
    for (final r in requests)
      if (r.method == 'POST' && r.url.path.startsWith('/printer/api/'))
        [
          r.url.queryParameters['a'],
          jsonDecode(r.url.queryParameters['data']!),
        ],
  ];

  test('offers downloads', () {
    expect(client().capabilities, contains(PrintServerCapability.download));
  });

  test('downloads a model with the API key header', () async {
    final bytes = await client().download(bracket);
    expect(bytes, [1, 2, 3]);
    final request = requests.single;
    expect(request.url.path, '/printer/model/mk3');
    expect(request.url.queryParameters, {'a': 'download', 'id': '12'});
    expect(request.headers['x-api-key'], 'fake-api-key');
  });

  test('lists render images and loads them with authentication', () async {
    final repetier = client();
    final thumbnails = await repetier.thumbnails(bracket);
    expect(thumbnails.map((t) => t.path), [
      'dyn/render_image?q=models&id=12&slug=mk3&t=s',
      'dyn/render_image?q=models&id=12&slug=mk3&t=m',
      'dyn/render_image?q=models&id=12&slug=mk3&t=l',
    ]);
    expect(requests, isEmpty);

    expect(await repetier.thumbnailBytes(thumbnails.first), [1, 2, 3]);
    final request = requests.single;
    expect(request.url.path, '/dyn/render_image');
    expect(request.url.queryParameters, {
      'q': 'models',
      'id': '12',
      'slug': 'mk3',
      't': 's',
    });
    expect(request.headers['x-api-key'], 'fake-api-key');
    expect(request.url.queryParameters.keys, isNot(contains('apikey')));
  });

  test('returns embedded thumbnail bytes without a request', () async {
    final bytes = Uint8List.fromList([9]);
    expect(
      await client().thumbnailBytes(
        Thumbnail(width: 1, height: 1, bytes: bytes),
      ),
      [9],
    );
    expect(requests, isEmpty);
  });

  test('rejects thumbnails outside dyn/render_image', () {
    final repetier = client();
    for (final path in [
      null,
      'printer/model/mk3?a=download&id=1',
      'http://other.example/dyn/render_image?id=1',
      '//other.example/dyn/render_image?id=1',
    ]) {
      expect(
        () =>
            repetier.thumbnailBytes(Thumbnail(width: 0, height: 0, path: path)),
        throwsArgumentError,
        reason: '$path',
      );
    }
    expect(requests, isEmpty);
  });

  test('deletes models and manages groups', () async {
    final repetier = client();
    await repetier.deleteFile(bracket);
    await repetier.createModelGroup('spare parts', printerId: 'mk3');
    await repetier.moveToGroup(bracket, 'spare parts');
    await repetier.deleteModelGroup('spare parts', printerId: 'mk3');
    expect(commands(), [
      [
        'removeModel',
        {'id': 12},
      ],
      [
        'addModelGroup',
        {'groupName': 'spare parts'},
      ],
      [
        'moveModelFileToGroup',
        {'groupName': 'spare parts', 'id': 12},
      ],
      [
        'delModelGroup',
        {'groupName': 'spare parts'},
      ],
    ]);
  });

  test('lists model groups', () async {
    answer = {
      'groupNames': ['#', 'parts', 'spare parts'],
      'ok': true,
    };
    expect(await client().modelGroups(printerId: 'mk3'), [
      '#',
      'parts',
      'spare parts',
    ]);
    expect(commands().single, ['listModelGroups', <String, Object?>{}]);
  });

  test('a refused group action is a server error', () async {
    answer = {'ok': false};
    await expectLater(
      client().createModelGroup('parts', printerId: 'mk3'),
      throwsA(
        isA<PrintServerException>().having(
          (e) => e.kind,
          'kind',
          PrintServerErrorKind.server,
        ),
      ),
    );
  });

  test('reads the free space of the first printer', () async {
    answer = {
      'available': 30000000000,
      'capacity': 64000000000,
      'free': 31000000000,
    };
    final space = await client().freeSpace();
    expect(space.available, 30000000000);
    expect(space.capacity, 64000000000);
    expect(space.free, 31000000000);
    expect(space.used, 34000000000);
    expect(requests.map((r) => r.url.path), [
      '/printer/list',
      '/printer/api/mk3',
    ]);
  });

  test('needs a model id', () {
    const file = RemoteFile(path: 'x', name: 'x');
    final repetier = client();
    expect(() => repetier.download(file), throwsArgumentError);
    expect(() => repetier.thumbnails(file), throwsArgumentError);
    expect(() => repetier.deleteFile(file), throwsArgumentError);
    expect(() => repetier.moveToGroup(file, 'parts'), throwsArgumentError);
  });
}
