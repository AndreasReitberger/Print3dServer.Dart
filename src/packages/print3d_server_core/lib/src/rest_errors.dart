import 'package:ar_rest_api_client/ar_rest_api_client.dart';
import 'package:print3d_server_core/src/exceptions.dart';

/// Maps `ar_rest_api_client` errors to [PrintServerException]s.
///
/// Connectors call their REST client inside [guardRest] so that the app
/// only sees [PrintServerException]s.
extension RestExceptionMapping on RestException {
  /// The [PrintServerException] for this error. The message names the
  /// request (method and path, never the query) and keeps no secrets.
  PrintServerException toPrintServerException() => PrintServerException(
    switch (this) {
      RestUnreachableException() => PrintServerErrorKind.unreachable,
      RestCancelledException() => PrintServerErrorKind.unreachable,
      RestTimeoutException() => PrintServerErrorKind.timeout,
      RestUnauthorizedException() => PrintServerErrorKind.unauthorized,
      RestForbiddenException() => PrintServerErrorKind.forbidden,
      RestNotFoundException() => PrintServerErrorKind.notFound,
      RestConflictException() => PrintServerErrorKind.conflict,
      RestRateLimitedException() => PrintServerErrorKind.server,
      RestServerException() => PrintServerErrorKind.server,
      RestBadResponseException() => PrintServerErrorKind.badResponse,
      RestDecodeException() => PrintServerErrorKind.badResponse,
    },
    message: '${request.method.verb} ${request.uri.path}',
    statusCode: statusCode,
    cause: this,
  );
}

/// A [RestCancelToken] that is cancelled when [cancel] completes, or
/// `null` without [cancel].
RestCancelToken? cancelTokenFor(Future<void>? cancel) {
  if (cancel == null) return null;
  final token = RestCancelToken();
  cancel.then((_) => token.cancel(), onError: (_) => token.cancel()).ignore();
  return token;
}

/// Runs [call] and rethrows a [RestException] as [PrintServerException].
///
/// A [FormatException] or [TypeError] from parsing a response becomes a
/// [PrintServerException] of kind [PrintServerErrorKind.badResponse].
Future<T> guardRest<T>(Future<T> Function() call) async {
  try {
    return await call();
  } on RestException catch (e) {
    throw e.toPrintServerException();
  } on FormatException catch (e) {
    throw PrintServerException(
      PrintServerErrorKind.badResponse,
      message: 'Unexpected response',
      cause: e,
    );
    // Parsing code casts JSON values; a wrong shape throws a TypeError.
    // ignore: avoid_catching_errors
  } on TypeError catch (e) {
    throw PrintServerException(
      PrintServerErrorKind.badResponse,
      message: 'Unexpected response',
      cause: e,
    );
  }
}
