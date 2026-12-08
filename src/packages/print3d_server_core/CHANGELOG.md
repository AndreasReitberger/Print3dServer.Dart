## 0.0.5

- Live status helpers: `webSocketUri` (ws/wss below the base path) and
  `webSocketStream`, a stream that opens a `RestWebSocket` on listen,
  closes it on cancel and reports errors as `PrintServerException`.
- Contract suite: `watch` must not open anything before it is listened to.

## 0.0.4

- `Thumbnail.width`/`height` may be 0 when the server does not report the
  size (OctoPrint); the contract suite accepts that.

## 0.0.3

- Contract test suite `package:print3d_server_core/contract.dart`:
  `runPrintServerContract` checks connection test, printers, files,
  metadata, download, history paging and status against recorded fixtures,
  plus errors (401, 403, 5xx, invalid JSON, unreachable, timeout,
  unsupported capabilities, no secrets in messages). Matchers
  `isPrintServerException` and `throwsPrintServerException`.
- `RestException.toPrintServerException()` and `guardRest` map
  `ar_rest_api_client` errors to `PrintServerException`.
- Depends on `ar_rest_api_client`.

## 0.0.2

- `PrintServerClient` interface (read-only, capabilities), `PrintServerRegistry`.
- Models: `ServerConnection` (JSON, no secrets), `PrintServerCredentials`,
  `ServerInfo`, `RemotePrinter`, `RemoteFile`, `SlicedFileMetadata`,
  `FilamentUsage`, `Thumbnail`, `PrintJob`, `PrinterStatus`, `Temperature`,
  `Page`.
- `PrintServerException` with `PrintServerErrorKind`.

## 0.0.1

- Package structure.
