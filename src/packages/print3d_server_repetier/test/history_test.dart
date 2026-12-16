import 'dart:convert';

import 'package:ar_rest_api_client/testing.dart';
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

  group('with fixtures', () {
    late FixtureClient fixtures;
    late RepetierClient repetier;

    setUp(() {
      fixtures = FixtureClient.fromDirectory('test/fixtures/repetier/1.4');
      repetier = RepetierClient(
        connection,
        const PrintServerCredentials(apiKey: 'rep-key'),
        httpClient: fixtures,
      );
    });

    tearDown(() async {
      await repetier.close();
      expect(fixtures.unmatched, isEmpty);
    });

    test('maps history entries to jobs', () async {
      final page = await repetier.jobHistory(limit: 2);
      expect(page.nextCursor, '2');
      final [running, finished] = page.items;
      expect(running.id, '31');
      expect(running.status, PrintJobStatus.inProgress);
      expect(running.endedAt, isNull);
      expect(running.printerId, 'prusa_mk4');

      expect(finished.status, PrintJobStatus.completed);
      expect(finished.startedAt, DateTime.utc(2026, 11, 30, 9, 6, 40));
      expect(finished.totalDuration, const Duration(seconds: 5660));
      expect(finished.printDuration, const Duration(seconds: 5540));
      expect(finished.filament.single.lengthMm, 6228.1);
    });

    test('stops paging at jobs older than since', () async {
      final page = await repetier.jobHistory(
        limit: 2,
        cursor: '2',
        since: DateTime.utc(2026, 11, 29),
      );
      expect(page.items.map((j) => j.id), ['27']);
      expect(page.nextCursor, isNull);
    });

    test('keeps the Repetier fields of an entry', () async {
      final [_, entry] = await repetier.history(limit: 2);
      expect(entry.statusCode, 1);
      expect(entry.printerName, 'Prusa MK4');
      expect(entry.costs, 1.97);
      expect(entry.notes, 'second batch');
      expect(entry.user, 'demo');
      expect(entry.estimatedTime!.inSeconds, 5421);
      expect(entry.pauseTime, const Duration(minutes: 2));
      expect(entry.hasReport, isTrue);
    });
  });

  group('requests', () {
    late List<http.Request> requests;
    late Object answer;
    late RepetierClient repetier;

    setUp(() {
      requests = [];
      answer = {'ok': true};
      repetier = RepetierClient(
        connection,
        const PrintServerCredentials(apiKey: 'fake-api-key'),
        httpClient: MockClient((request) async {
          requests.add(request);
          if (request.url.path.startsWith('/printer/export/')) {
            return http.Response.bytes(
              utf8.encode('%PDF-1.4'),
              200,
              headers: {'content-type': 'application/pdf'},
            );
          }
          return http.Response(
            jsonEncode(answer),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
    });

    Map<String, Object?> data(http.Request request) =>
        jsonDecode(request.url.queryParameters['data']!)
            as Map<String, Object?>;

    test('lists one printer and maps unknown codes', () async {
      answer = {
        'list': [
          {
            'id': 3,
            'filename': 'x.gcode',
            'startTime': 1796000000,
            'endTime': 1796000100,
            'status': 7,
          },
        ],
      };
      final page = await repetier.jobHistory(printerId: 'mk3', limit: 5);
      expect(page.items.single.status, PrintJobStatus.unknown);
      expect(page.nextCursor, isNull);
      expect(requests.single.url.queryParameters['a'], 'historyList');
      expect(data(requests.single), {
        'allPrinter': false,
        'limit': 5,
        'page': 0,
        'slug': 'mk3',
        'start': 0,
        'uuid': '',
      });
    });

    test('reads the summary of a year', () async {
      answer = {
        'list': [
          {
            'aborted': 1,
            'computed': 7200,
            'costs': 3.5,
            'filament': 12000.5,
            'finished': 4,
            'month': 11,
            'num': 5,
            'real': 7500,
            'year': 2026,
          },
        ],
      };
      final [month] = await repetier.historySummary(2026, printerId: 'mk3');
      expect(month.year, 2026);
      expect(month.month, 11);
      expect(month.jobs, 5);
      expect(month.finished, 4);
      expect(month.aborted, 1);
      expect(month.printTime, const Duration(seconds: 7500));
      expect(month.estimatedTime, const Duration(hours: 2));
      expect(month.filamentMm, 12000.5);
      expect(month.costs, 3.5);
      expect(data(requests.single), {
        'allPrinter': false,
        'slug': 'mk3',
        'year': 2026,
      });
    });

    test('deletes entries and loads reports', () async {
      await repetier.deleteHistoryEntry('30', printerId: 'mk3');
      expect(requests.single.url.queryParameters['a'], 'historyDeleteEntry');
      expect(data(requests.single), {'id': 30});

      final pdf = await repetier.historyReport('30', printerId: 'mk3');
      expect(utf8.decode(pdf), '%PDF-1.4');
      final report = requests.last;
      expect(report.url.path, '/printer/export/mk3');
      expect(report.url.queryParameters, {'a': 'history_report', 'id': '30'});
      expect(report.headers['x-api-key'], 'fake-api-key');
    });

    test('rejects invalid ids, cursors and limits before any request', () {
      expect(() => repetier.deleteHistoryEntry('abc'), throwsArgumentError);
      expect(() => repetier.historyReport('abc'), throwsArgumentError);
      expect(() => repetier.jobHistory(cursor: 'x'), throwsArgumentError);
      expect(() => repetier.jobHistory(limit: 0), throwsRangeError);
      expect(() => repetier.history(start: -1), throwsRangeError);
      expect(requests, isEmpty);
    });
  });
}
