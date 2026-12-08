import 'package:print3d_server_core/src/enums.dart';
import 'package:print3d_server_core/src/exceptions.dart';
import 'package:test/test.dart';

/// Matches a [PrintServerException] of [kind].
///
/// [statusCode] and [capability] are checked when given.
Matcher isPrintServerException(
  PrintServerErrorKind kind, {
  int? statusCode,
  PrintServerCapability? capability,
}) {
  var matcher = isA<PrintServerException>().having((e) => e.kind, 'kind', kind);
  if (statusCode != null) {
    matcher = matcher.having((e) => e.statusCode, 'statusCode', statusCode);
  }
  if (capability != null) {
    matcher = matcher.having((e) => e.capability, 'capability', capability);
  }
  return matcher;
}

/// Matches a call or future that throws a [PrintServerException] of [kind].
Matcher throwsPrintServerException(
  PrintServerErrorKind kind, {
  int? statusCode,
  PrintServerCapability? capability,
}) => throwsA(
  isPrintServerException(kind, statusCode: statusCode, capability: capability),
);
