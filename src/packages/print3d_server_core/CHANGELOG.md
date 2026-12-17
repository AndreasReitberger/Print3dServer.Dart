## 0.0.13

- `PrintServerType.prusaConnect` for Prusa Connect, the self-hosted
  printer server (`print3d_server_prusaconnect`).

## 0.0.12

- `Webcam`: `id`, `service` (`WebcamService`), `rotation`,
  `flipHorizontal`, `flipVertical`, `targetFps` and `aspectRatio`.
- `parseAspectRatio` for `W:H` values.

## 0.0.11

- `PrintServerControl.uploadStream`: uploads from a stream with a known
  length, reports progress (`UploadProgress`) and can be cancelled.
- Helpers for connectors: `trackUploadProgress`, `readUploadContent` and
  `cancelTokenFor`.

## 0.0.10

- `Temperature.power`: heater power from 0 to 1.
- `PrinterStatus.message`: message for the current state, for example the
  reason of an error.

## 0.0.9

- **Breaking:** the contract test suite moved to the new package
  `print3d_server_contract`; `package:print3d_server_core/contract.dart` is
  gone and the core no longer depends on `package:test`.

## 0.0.8

- Allow `test` 1.32 (`test_api` 0.7.14) so Flutter apps can depend on the
  core: `flutter_test` pins that `test_api` version.

## 0.0.7

- `PrintServerType.prusaLink` for the PrusaLink connector.

## 0.0.6

- `PrintServerControl` (optional interface, capability `control`):
  `startPrint`, `pause`, `resume`, `cancel`, `upload`, `sendGcode`,
  `setTemperature`, `setFanSpeed`, and `webcams` (capability `webcam`)
  returning `Webcam` entries.
- Helpers `fanSpeedToPwm`, `checkTargetTemperature`, `resolveWebcamUri`,
  `requireCapability`.
- New error kind `conflict` for HTTP 409 (printer not in a state that
  allows the call); it was `server` before.
- Contract suite: a connector that offers `control` or `webcam` must
  implement `PrintServerControl`.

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
