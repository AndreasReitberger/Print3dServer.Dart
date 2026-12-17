import 'dart:async';

import 'package:ar_rest_api_client/ar_rest_api_client.dart'
    hide packageName, packageVersion;
import 'package:http/http.dart' as http;
import 'package:print3d_server_core/print3d_server_core.dart'
    hide packageName, packageVersion;
import 'package:print3d_server_prusaconnect/src/package_info.dart';

/// What an API credential of Prusa Connect may do. Each scope includes the
/// one before it.
enum PrusaConnectScope {
  /// See printers, prints, files and history; changes nothing.
  read,

  /// Also start, pause and stop prints, send commands and upload files.
  operate,

  /// Everything the person may do, including managing the server.
  administer,
}

/// A pairing request the person still has to approve.
///
/// Show [userCode] and [verificationUri] to the person, or open
/// [verificationUriComplete] for them, then call
/// [PrusaConnectPairing.waitForApproval].
final class PrusaConnectPairingRequest {
  /// Creates a request; normally returned by [PrusaConnectPairing.request].
  const new({
    required this.deviceCode,
    required this.userCode,
    required this.verificationUri,
    required this.expiresAt,
    this.verificationUriComplete,
    this.interval = const Duration(seconds: 5),
  });

  /// Secret code the app polls with. Never show or log it.
  final String deviceCode;

  /// Short code the person compares on the approval page, for example
  /// `BCDF-GHJK`.
  final String userCode;

  /// Page where the person signs in and approves the app.
  final Uri verificationUri;

  /// [verificationUri] with the code filled in, if the server sent it.
  final Uri? verificationUriComplete;

  /// When the request expires (ten minutes after it was made).
  final DateTime expiresAt;

  /// Time to wait between two polls.
  final Duration interval;

  @override
  String toString() => 'PrusaConnectPairingRequest($userCode)';
}

/// The credential a person approved for the app.
final class PrusaConnectCredential {
  /// Creates a credential; normally returned by
  /// [PrusaConnectPairing.waitForApproval].
  const new({
    required this.token,
    this.accessToken,
    this.id,
    this.name,
    this.expiresAt,
    this.scopes = const {},
  });

  /// The bearer token, for `PrintServerCredentials.token`.
  final String token;

  /// The same token in the shape of a JWT, if the server sent it.
  final String? accessToken;

  /// Id of the credential on the server (the person can revoke it there).
  final String? id;

  /// Name the credential is listed under, the app name.
  final String? name;

  /// When the token stops working (90 days after the approval). Pair
  /// again after a `401`.
  final DateTime? expiresAt;

  /// What the token may do.
  final Set<PrusaConnectScope> scopes;

  @override
  String toString() => 'PrusaConnectCredential($id, redacted)';
}

/// Prusa Connect app pairing (OAuth 2.0 device authorization grant, RFC
/// 8628): the app asks for a credential, the person approves it in the
/// browser, and the app collects the token. Nobody copies a secret.
///
/// ```dart
/// final pairing = PrusaConnectPairing(Uri.parse('http://connect.local:8080'));
/// final request = await pairing.request('3D Print Cost Calculator');
/// showCode(request.userCode, request.verificationUriComplete);
/// final credential = await pairing.waitForApproval(request);
/// pairing.close();
/// ```
final class PrusaConnectPairing {
  /// Creates the flow for the Prusa Connect server at [baseUri].
  ///
  /// [slowDownStep] is what a poll the server calls too soon adds to the
  /// interval (RFC 8628 section 3.5); tests can shorten it.
  new(
    Uri baseUri, {
    http.Client? httpClient,
    Duration timeout = const Duration(seconds: 15),
    this.slowDownStep = const Duration(seconds: 5),
  }) : _rest = RestApiClient(
         baseUri: baseUri,
         httpClient: httpClient,
         timeout: timeout,
         retry: RetryPolicy.none,
         userAgent: '$packageName/$packageVersion',
       );

  /// What a poll adds to the interval when the server says it came too
  /// soon.
  final Duration slowDownStep;

  final RestApiClient _rest;

  /// Asks the server for a credential for [appName] with [scopes].
  ///
  /// Needs no credential. The name is shown to the person on the approval
  /// page.
  Future<PrusaConnectPairingRequest> request(
    String appName, {
    Set<PrusaConnectScope> scopes = const {PrusaConnectScope.read},
    RestCancelToken? cancelToken,
  }) => guardRest(() async {
    final response = await _rest.post(
      'api/v1/auth/app-pairings',
      body: RestBody.json({
        'app_name': appName,
        'scopes': [for (final s in scopes) s.name],
      }),
      cancelToken: cancelToken,
    );
    final json = response.ensureSuccess().json! as Map<String, dynamic>;
    final complete = json['verification_uri_complete'] as String?;
    final interval = (json['interval'] as num?)?.toInt();
    final expiresIn = (json['expires_in'] as num?)?.toInt() ?? 600;
    return PrusaConnectPairingRequest(
      deviceCode: json['device_code'] as String,
      userCode: json['user_code'] as String,
      verificationUri: Uri.parse(json['verification_uri'] as String),
      verificationUriComplete: complete == null ? null : Uri.parse(complete),
      expiresAt: DateTime.now().add(Duration(seconds: expiresIn)),
      interval: interval == null || interval <= 0
          ? const Duration(seconds: 5)
          : Duration(seconds: interval),
    );
  });

  /// Polls until the person approved [request] and returns the credential.
  ///
  /// Throws a [PrintServerException] of kind `forbidden` if the person
  /// denied it, `timeout` if it expired, `notFound` if the server no longer
  /// knows it (already collected or never issued). Cancelling
  /// [cancelToken] ends the wait with kind `unreachable`.
  Future<PrusaConnectCredential> waitForApproval(
    PrusaConnectPairingRequest request, {
    RestCancelToken? cancelToken,
  }) => guardRest(() async {
    var interval = request.interval;
    while (true) {
      final response = await _rest.post(
        'api/v1/auth/app-pairings/token',
        body: RestBody.json({'device_code': request.deviceCode}),
        cancelToken: cancelToken,
      );
      if (response.isSuccess) {
        return _credential(response.json! as Map<String, dynamic>);
      }
      final code = _problemCode(response);
      switch (code) {
        case 'core.auth/APP_PAIRING_PENDING':
          break;
        case 'core.auth/APP_PAIRING_SLOW_DOWN':
          interval += slowDownStep;
        case 'core.auth/APP_PAIRING_DENIED':
          throw PrintServerException(
            PrintServerErrorKind.forbidden,
            message: 'The pairing was denied',
            statusCode: response.statusCode,
          );
        case 'core.auth/APP_PAIRING_EXPIRED':
          throw PrintServerException(
            PrintServerErrorKind.timeout,
            message: 'The pairing expired before it was approved',
            statusCode: response.statusCode,
          );
        case 'core.auth/APP_PAIRING_UNKNOWN':
          throw PrintServerException(
            PrintServerErrorKind.notFound,
            message: 'The server knows no such pairing',
            statusCode: response.statusCode,
          );
        default:
          response.ensureSuccess();
      }
      if (DateTime.now().add(interval).isAfter(request.expiresAt)) {
        throw const PrintServerException(
          PrintServerErrorKind.timeout,
          message: 'The pairing expired before it was approved',
        );
      }
      await _delay(interval, cancelToken);
    }
  });

  static Future<void> _delay(Duration delay, RestCancelToken? cancelToken) {
    final waited = Future<void>.delayed(delay);
    return cancelToken == null
        ? waited
        : Future.any([waited, cancelToken.whenCancelled]);
  }

  static String? _problemCode(RestResponse response) {
    try {
      final json = response.json;
      return json is Map<String, dynamic> ? json['code'] as String? : null;
    } on FormatException {
      return null;
    }
  }

  static PrusaConnectCredential _credential(Map<String, dynamic> json) =>
      PrusaConnectCredential(
        token: json['token'] as String,
        accessToken: json['access_token'] as String?,
        id: json['id'] as String?,
        name: json['name'] as String?,
        expiresAt: DateTime.tryParse(json['expires_at'] as String? ?? ''),
        scopes: {
          for (final s in (json['scopes'] as List<dynamic>? ?? const []))
            ?PrusaConnectScope.values.asNameMap()[s],
        },
      );

  /// Closes the HTTP client if this instance created it.
  void close() => _rest.close();
}
