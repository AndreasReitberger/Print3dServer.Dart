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

## License

Apache License 2.0, see [LICENSE](LICENSE).

### Prusa printers

`print3d_server_prusalink` talks to PrusaLink, the local API (`/api/v1`) of Original Prusa printers with Buddy firmware. Use `PrintServerAuthKind.login` with the user name (`maker` unless changed) and the password shown on the printer under Settings > Network > PrusaLink; the connector answers with HTTP Digest auth. PrusaLink keeps no job history and has no WebSocket, so `watch()` polls `/api/v1/status` (`pollInterval`, 2 seconds by default). Control covers start, pause, resume, cancel, upload and camera snapshots; G-code, temperature and fan calls throw `unsupported`.

`print3d_server_prusaconnect` talks to [Prusa Connect](https://github.com/prusa3d/prusa-connect), the printer server Prusa Research publishes to run on your own hardware (public beta, API `/api/v1`, tested with 0.1.0-beta.4). One server serves every printer that dialled in to it, so printer ids are its device ids. Use `PrintServerAuthKind.apiKey` with an API credential of the server (Settings > API credentials, the `read` scope is enough to read, `operate` to control) in `credentials.token` or `credentials.apiKey`; it is sent as bearer token. Instead of a pasted credential, apps can pair: `PrusaConnectPairing.request(appName)` returns a short code and the approval page, the person approves it in the browser, and `waitForApproval` returns the token (valid 90 days; pair again after a `401`). Files are the print files of the server's own storages, with the path `<storage>/<path>`. The job history covers the whole fleet (or one printer) and reads the filament used and the print time from the server's stored `job.settled` events. `watch()` follows the server's event stream (server-sent events) and polls the device (`pollInterval`, 2 seconds by default) when the stream fails or with `liveEvents: false`. Control (pause, resume, cancel, print a server file, upload, temperatures, cameras) needs a credential with the `operate` scope; raw G-code needs an extra grant on the server, and there is no fan command. The server announces itself over mDNS as `_prusa-connect._tcp` on port 8080.

The cloud service connect.prusa3d.com is not supported: its mobile API is marked deprecated and is not publicly documented, and login only works with the OAuth client ids of Prusa's own apps.
