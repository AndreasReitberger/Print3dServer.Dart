/// Shared contract test suite for `PrintServerClient` connectors.
///
/// Every connector runs `runPrintServerContract` against its recorded,
/// anonymised fixtures, so that all servers behave the same for the app.
/// This library depends on `package:test`; import it from tests only.
library;

export 'src/contract/contract_suite.dart';
export 'src/contract/matchers.dart';
