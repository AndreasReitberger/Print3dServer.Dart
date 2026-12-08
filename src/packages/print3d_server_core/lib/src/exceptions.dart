import 'package:print3d_server_core/src/enums.dart';

/// Why a print server call failed.
enum PrintServerErrorKind {
  /// The server could not be reached (offline, DNS, refused, TLS).
  unreachable,

  /// The request timed out.
  timeout,

  /// The credentials were missing or rejected.
  unauthorized,

  /// The user is authenticated but not allowed to do this.
  forbidden,

  /// The file, printer or job does not exist.
  notFound,

  /// The server or connector does not support the call.
  unsupported,

  /// The printer is not in a state that allows this (HTTP 409), for
  /// example pausing without a running job.
  conflict,

  /// The server answered with an error (5xx) or an unexpected response.
  server,

  /// The response could not be parsed.
  badResponse,
}

/// Error thrown by `PrintServerClient` implementations.
///
/// Messages never contain secrets; apps map [kind] to their own texts.
final class PrintServerException implements Exception {
  /// Creates an exception.
  const new(
    this.kind, {
    this.message,
    this.statusCode,
    this.capability,
    this.cause,
  });

  /// The call needs a [capability] the connector does not offer.
  const factory unsupported(PrintServerCapability capability) =
      PrintServerException._unsupported;

  const new _unsupported(PrintServerCapability this.capability)
    : kind = PrintServerErrorKind.unsupported,
      message = null,
      statusCode = null,
      cause = null;

  /// Category of the failure.
  final PrintServerErrorKind kind;

  /// Short technical description (no secrets).
  final String? message;

  /// HTTP status code, if a response was received.
  final int? statusCode;

  /// Missing capability for [PrintServerErrorKind.unsupported].
  final PrintServerCapability? capability;

  /// Underlying error, if any.
  final Object? cause;

  @override
  String toString() => [
    'PrintServerException(${kind.name}',
    if (statusCode != null) ', $statusCode',
    if (capability != null) ', ${capability!.name}',
    if (message != null) ': $message',
    ')',
  ].join();
}
