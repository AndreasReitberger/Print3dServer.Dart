# Print3dServer.Dart

The Dart version of our [`Print3dServer.Core`](https://github.com/AndreasReitberger/Print3dServer.Core)
library family: clients for 3D print servers behind one common interface.

| Package | Path | Server | C# counterpart |
| --- | --- | --- | --- |
| `print3d_server_core` | [`src/packages/print3d_server_core`](src/packages/print3d_server_core) | Interface, models, errors, contract tests | [Print3dServer.Core](https://github.com/AndreasReitberger/Print3dServer.Core) |
| `print3d_server_octoprint` | [`src/packages/print3d_server_octoprint`](src/packages/print3d_server_octoprint) | [OctoPrint](https://github.com/OctoPrint/OctoPrint) | [OctoPrintRestApiSharp](https://github.com/AndreasReitberger/OctoPrintRestApiSharp) |
| `print3d_server_moonraker` | [`src/packages/print3d_server_moonraker`](src/packages/print3d_server_moonraker) | [Moonraker](https://github.com/Arksine/moonraker) (Klipper, Mainsail, Fluidd) | [KlipperRestApiSharp](https://github.com/AndreasReitberger/KlipperRestApiSharp) |
| `print3d_server_repetier` | [`src/packages/print3d_server_repetier`](src/packages/print3d_server_repetier) | [Repetier-Server](https://github.com/repetier/Repetier-Server) | [RepetierServerSharpApi](https://github.com/AndreasReitberger/RepetierServerSharpApi) |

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
3. Record anonymised fixtures and run the contract test suite.

## License

Apache License 2.0, see [LICENSE](LICENSE).
