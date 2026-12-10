/// Shared contract test suite for `PrintServerClient` connectors.
///
/// Every connector runs `runPrintServerContract` against its recorded,
/// anonymised fixtures, so that all servers behave the same for the app.
/// Use this package as a dev dependency: it depends on `package:test`.
library;

export 'src/contract_suite.dart';
export 'src/matchers.dart';
