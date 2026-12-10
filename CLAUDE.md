# Notes for Claude

- Pub workspace in `src/` (root `src/pubspec.yaml`), packages in
  `src/packages/`: `print3d_server_core` (interface, models, errors),
  `print3d_server_contract` (shared contract tests) and one package per
  server (`print3d_server_octoprint`, `print3d_server_moonraker`,
  `print3d_server_repetier`, `print3d_server_prusalink`). Run `dart pub get`,
  `dart format .` and `dart analyze --fatal-infos` in `src/`, `dart test` in
  each package. CI checks formatting, so format after every edit.
- The repository root holds only README, LICENSE, CLAUDE.md, `.github/` and
  `docs/`. Source code always goes under `src/`.
- Pure Dart, no Flutter dependency. HTTP, auth, errors and WebSockets come from
  `ar_rest_api_client` (https://github.com/AndreasReitberger/RestApiClient.Dart,
  git dependency, `path: src`), used by composition.
- The interface starts read-only (server info, printers, files, metadata, job
  history, status, live status). Printer control is an optional capability.
  Do not port the large stateful C# `IPrint3dServerClient` 1:1.
- Every connector runs the shared contract test suite from
  `print3d_server_contract` (dev dependency; the core must not depend on
  `package:test`, apps would get it at runtime) against recorded, anonymised fixtures
  (`test/fixtures/<version>/`). Never commit real API keys, tokens or host names.
- Reference implementations (C#):
  https://github.com/AndreasReitberger/Print3dServer.Core,
  https://github.com/AndreasReitberger/OctoPrintRestApiSharp,
  https://github.com/AndreasReitberger/KlipperRestApiSharp,
  https://github.com/AndreasReitberger/RepetierServerSharpApi.
  Server sources: OctoPrint/OctoPrint, Arksine/moonraker,
  repetier/Repetier-Server.
- Public API is documented with `///` (very_good_analysis). Keep
  `packageVersion` in each `lib/src/package_info.dart` in sync with its
  `pubspec.yaml` and add an entry to its `CHANGELOG.md`.
- Workflow: English GitHub issue first (type Task or Feature, assigned to
  AndreasReitberger, current milestone), branch `<issue number>-<title slug>`,
  PR with `Closes #<n>` assigned to AndreasReitberger. One issue at a time:
  wait for the merge before starting the next one.
