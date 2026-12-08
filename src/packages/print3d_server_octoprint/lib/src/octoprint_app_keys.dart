import 'dart:async';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    hide packageName, packageVersion;
import 'package:http/http.dart' as http;
import 'package:print3d_server_core/print3d_server_core.dart'
    hide packageName, packageVersion;
import 'package:print3d_server_octoprint/src/package_info.dart';

/// OctoPrint's Application Keys flow: the app asks for a key and the user
/// approves it in the OctoPrint UI, so nobody has to copy API keys.
///
/// ```dart
/// final keys = OctoPrintAppKeys(Uri.parse('http://octopi.local/'));
/// if (await keys.isSupported()) {
///   final apiKey = await keys.requestKey('3D Print Cost Calculator');
/// }
/// ```
final class OctoPrintAppKeys {
  /// Creates the flow for the OctoPrint instance at [baseUri].
  new(
    Uri baseUri, {
    http.Client? httpClient,
    Duration timeout = const Duration(seconds: 15),
  }) : _rest = RestApiClient(
         baseUri: baseUri,
         httpClient: httpClient,
         timeout: timeout,
         retry: RetryPolicy.none,
         userAgent: '$packageName/$packageVersion',
       );

  final RestApiClient _rest;

  /// Whether the server offers the flow (`204` on the probe).
  Future<bool> isSupported() => guardRest(() async {
    final response = await _rest.get('plugin/appkeys/probe');
    return response.statusCode == 204;
  });

  /// Asks for a key for [app] (optionally for [user]) and waits until the
  /// user approves it in OctoPrint.
  ///
  /// Polls every [pollInterval]. Throws a [PrintServerException] of kind
  /// `forbidden` if the request is denied or expires, and of kind `timeout`
  /// after [timeout].
  Future<String> requestKey(
    String app, {
    String? user,
    Duration pollInterval = const Duration(seconds: 1),
    Duration timeout = const Duration(minutes: 5),
    RestCancelToken? cancelToken,
  }) => guardRest(() async {
    final request = await _rest.post(
      'plugin/appkeys/request',
      body: RestBody.json({'app': app, 'user': ?user}),
      cancelToken: cancelToken,
    );
    final token =
        (request.ensureSuccess().json! as Map<String, dynamic>)['app_token']
            as String;
    final deadline = DateTime.now().add(timeout);
    while (true) {
      final poll = await _rest.get(
        'plugin/appkeys/request/${Uri.encodeComponent(token)}',
        cancelToken: cancelToken,
      );
      if (poll.statusCode == 200) {
        return (poll.json! as Map<String, dynamic>)['api_key'] as String;
      }
      if (poll.statusCode == 404) {
        throw const PrintServerException(
          PrintServerErrorKind.forbidden,
          message: 'Application key request denied or expired',
          statusCode: 404,
        );
      }
      poll.ensureSuccess();
      if (DateTime.now().isAfter(deadline)) {
        throw const PrintServerException(
          PrintServerErrorKind.timeout,
          message: 'Application key request not approved in time',
        );
      }
      await Future<void>.delayed(pollInterval);
    }
  });

  /// Closes the HTTP client if this instance created it.
  void close() => _rest.close();
}
