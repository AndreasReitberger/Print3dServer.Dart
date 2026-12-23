# Print3dServer.Dart

The Dart version of our [`Print3dServer.Core`](https://github.com/AndreasReitberger/Print3dServer.Core)
library family: clients for 3D print servers behind one common interface.

| Package | Path | Server | C# counterpart |
| --- | --- | --- | --- |
| `print3d_server_core` | [`src/packages/print3d_server_core`](src/packages/print3d_server_core) | Interface, models, errors | [Print3dServer.Core](https://github.com/AndreasReitberger/Print3dServer.Core) |
| `print3d_server_contract` | [`src/packages/print3d_server_contract`](src/packages/print3d_server_contract) | Shared contract test suite (dev dependency of every connector) | |
| `print3d_server_octoprint` | [`src/packages/print3d_server_octoprint`](src/packages/print3d_server_octoprint) | [OctoPrint](https://github.com/OctoPrint/OctoPrint) | [OctoPrintRestApiSharp](https://github.com/AndreasReitberger/OctoPrintRestApiSharp) |
| `print3d_server_moonraker` | [`src/packages/print3d_server_moonraker`](src/packages/print3d_server_moonraker) | [Moonraker](https://github.com/Arksine/moonraker) (Klipper, Mainsail, Fluidd) | [KlipperRestApiSharp](https://github.com/AndreasReitberger/KlipperRestApiSharp) |
| `print3d_server_repetier` | [`src/packages/print3d_server_repetier`](src/packages/print3d_server_repetier) | [Repetier-Server](https://github.com/repetier/Repetier-Server) | [RepetierServerSharpApi](https://github.com/AndreasReitberger/RepetierServerSharpApi) |
| `print3d_server_prusalink` | [`src/packages/print3d_server_prusalink`](src/packages/print3d_server_prusalink) | [PrusaLink](https://github.com/prusa3d/Prusa-Link-Web) (Original Prusa MK4, MK3.9, XL, MINI, CORE One) | - |
| `print3d_server_prusaconnect` | [`src/packages/print3d_server_prusaconnect`](src/packages/print3d_server_prusaconnect) | [Prusa Connect](https://github.com/prusa3d/prusa-connect) (self-hosted printer server) | - |

All packages build on [RestApiClient.Dart](https://github.com/AndreasReitberger/RestApiClient.Dart) (`ar_rest_api_client`).

## Status

Work in progress, see the [0.1.0 milestone](https://github.com/AndreasReitberger/Print3dServer.Dart/milestone/1).
The first version reads server info, printers, files with slicer metadata, job history and printer status. Printer control follows later as an optional capability.

## Usage

Until the packages are published on pub.dev, add the connectors you need as git dependencies:

```yaml
dependencies:
  print3d_server_core:
    git:
      url: https://github.com/AndreasReitberger/Print3dServer.Dart.git
      path: src/packages/print3d_server_core
      ref: main
  print3d_server_moonraker:
    git:
      url: https://github.com/AndreasReitberger/Print3dServer.Dart.git
      path: src/packages/print3d_server_moonraker
      ref: main
```

## Development

```sh
cd src
dart pub get
dart format .
dart analyze --fatal-infos
for p in packages/*/; do (cd "$p" && dart test); done
```

### Adding a connector

1. Create `src/packages/print3d_server_<name>` with `resolution: workspace` and add it to `workspace:` in `src/pubspec.yaml`.
2. Implement `PrintServerClient` from `print3d_server_core`.
3. Record anonymised fixtures and run the contract test suite (see below).

### Live status

`watch()` streams `PrinterStatus` over the server's WebSocket (OctoPrint push API, Moonraker JSON-RPC, Repetier-Server socket). The socket is opened when the stream is listened to and closed when the subscription is cancelled; reconnects come from `RestWebSocket`. Connectors take a `webSocketConnector` so tests can use `FakeWebSocketServer` from `package:ar_rest_api_client/testing.dart`.

### Printer control

Control is optional and kept out of `PrintServerClient`, so read-only use is unaffected. Connectors that support it also implement `PrintServerControl` (start, pause, resume, cancel, upload, G-code, temperatures, fan, webcams). Check the capability first, and ask the user before calling: these calls move a real machine.

```dart
if (client case final PrintServerControl control
    when client.capabilities.contains(PrintServerCapability.control)) {
  await control.pause();
}
```

### Contract tests and fixtures

Every connector runs the shared suite from `package:print3d_server_contract/print3d_server_contract.dart` (a dev dependency, so apps do not get `package:test`) against recorded responses of real servers:

```dart
import 'package:print3d_server_contract/print3d_server_contract.dart';
import 'package:print3d_server_core/print3d_server_core.dart';

void main() {
  runPrintServerContract(
    type: PrintServerType.moonraker,
    create: (setup) => MoonrakerClient(
      setup.connection,
      setup.credentials,
      httpClient: setup.httpClient,
      timeout: setup.timeout,
      retry: setup.retry,
    ),
    fixturesDirectory: 'test/fixtures/moonraker',
    versions: const {
      'v0.9': ContractExpectations(serverVersion: 'v0.9.3', metadataPath: 'benchy.gcode', jobCount: 3),
    },
  );
}
```

Fixtures live in `test/fixtures/<server>/<version>/`, one JSON file per request in the format of `Fixture` from `package:ar_rest_api_client/testing.dart`. Files are matched in path order, so put a fixture with more query parameters (for example `cursor`) before the one without. A test fails if the connector sends a request without a fixture. The error tests (401, 403, 5xx, invalid JSON, unreachable, timeout, unsupported capabilities, no secrets in messages) need no fixtures. `test/fixtures/sample/` in `print3d_server_core` shows a complete set.

To record fixtures from your own server:

1. Wrap the HTTP client in `RecordingClient` from `package:ar_rest_api_client/testing.dart` and run the connector calls once against the server.
2. Call `writeTo('test/fixtures/<server>/<version>')`. The recorder replaces the host with `printer.local` and removes API keys, tokens, passwords and cookies.
3. Review every file before committing: replace serial numbers, user names, real file names and IP addresses in the bodies, and shorten long lists. Never commit real API keys, tokens or host names.

### Repetier live tests

The opt-in test `src/packages/print3d_server_repetier/test/live_server_test.dart`
uses the local process environment for `REPETIER_LIVE_URL` and
`REPETIER_LIVE_API_KEY`. It exercises read-only requests only; an HTTP
allowlist also blocks printer-control, file-management, and other mutating
requests. It downloads only a listed G-code file of at most 1 MiB, and does
not download history reports or read the unbounded console log. It checks at
most three file metadata entries on the first printer to keep requests
bounded. Live status works over HTTPS or, with the HTTP opt-in below, over
unencrypted WebSockets. Repetier puts the API key in the WebSocket URL, so
HTTP mode can expose it to network observers and URL logs.

On Windows, run this from the repository root in PowerShell. The API key is
entered through a masked secure prompt, not included in the command or shell
history, and the temporary environment variables are cleared afterward:

```powershell
$env:REPETIER_LIVE_URL = Read-Host "Repetier URL (https://server:3344)"
$secret = Read-Host "Repetier API key" -AsSecureString
$secretPtr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secret)
try {
  $env:REPETIER_LIVE_API_KEY = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($secretPtr)
} finally {
  [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($secretPtr)
  $secret.Dispose()
}
try {
  Push-Location src\packages\print3d_server_repetier
  dart test test\live_server_test.dart
} finally {
  Pop-Location
  [Environment]::SetEnvironmentVariable("REPETIER_LIVE_URL", $null, "Process")
  [Environment]::SetEnvironmentVariable("REPETIER_LIVE_API_KEY", $null, "Process")
  [Environment]::SetEnvironmentVariable("REPETIER_LIVE_ALLOW_HTTP", $null, "Process")
}
```

Use an API key limited to read-only access if the server supports that. HTTPS
is required by default. For a trusted local network only, REST and live status
tests may be allowed over HTTP by setting `$env:REPETIER_LIVE_ALLOW_HTTP = "1"`
before running the test. This also sends the WebSocket API key in a `ws://`
URL; network observers and server/proxy logs may capture it. Do not enable
this on an untrusted network. The key exists in this PowerShell process
environment while the test runs, so only run it on a trusted machine.

### Windows Repetier tester app

The first provider-specific desktop tester is
[`apps/repetier_live_tester`](apps/repetier_live_tester). It exercises
Repetier printers and per-printer WebSocket status/progress, webcams, files
and metadata, history, queues, and other read-only server data. Webcam URLs
are constructed from the configured server, selected printer, and camera
index. The URL is
remembered in app preferences; the API key can be stored in Windows-protected
secure storage. The app deliberately has no printer-control actions. See the
[app README](apps/repetier_live_tester/README.md) for run instructions and
HTTP/WebSocket security notes.

## License

Apache License 2.0, see [LICENSE](LICENSE).

### Prusa printers

`print3d_server_prusalink` talks to PrusaLink, the local API (`/api/v1`) of Original Prusa printers with Buddy firmware. Use `PrintServerAuthKind.login` with the user name (`maker` unless changed) and the password shown on the printer under Settings > Network > PrusaLink; the connector answers with HTTP Digest auth. PrusaLink keeps no job history and has no WebSocket, so `watch()` polls `/api/v1/status` (`pollInterval`, 2 seconds by default). Control covers start, pause, resume, cancel, upload and camera snapshots; G-code, temperature and fan calls throw `unsupported`.

`print3d_server_prusaconnect` talks to [Prusa Connect](https://github.com/prusa3d/prusa-connect), the printer server Prusa Research publishes to run on your own hardware (public beta, API `/api/v1`, tested with 0.1.0-beta.4). One server serves every printer that dialled in to it, so printer ids are its device ids. Use `PrintServerAuthKind.apiKey` with an API credential of the server (Settings > API credentials, the `read` scope is enough to read, `operate` to control) in `credentials.token` or `credentials.apiKey`; it is sent as bearer token. Instead of a pasted credential, apps can pair: `PrusaConnectPairing.request(appName)` returns a short code and the approval page, the person approves it in the browser, and `waitForApproval` returns the token (valid 90 days; pair again after a `401`). Files are the print files of the server's own storages, with the path `<storage>/<path>`. The job history covers the whole fleet (or one printer) and reads the filament used and the print time from the server's stored `job.settled` events. `watch()` follows the server's event stream (server-sent events) and polls the device (`pollInterval`, 2 seconds by default) when the stream fails or with `liveEvents: false`. Control (pause, resume, cancel, print a server file, upload, temperatures, cameras) needs a credential with the `operate` scope; raw G-code needs an extra grant on the server, and there is no fan command. The server announces itself over mDNS as `_prusa-connect._tcp` on port 8080.

The cloud service connect.prusa3d.com is not supported: its mobile API is marked deprecated and is not publicly documented, and login only works with the OAuth client ids of Prusa's own apps.
