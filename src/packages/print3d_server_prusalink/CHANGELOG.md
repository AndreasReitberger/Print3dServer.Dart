## 0.0.7

- Uploads may take up to 30 minutes instead of the request timeout, so large
  files on slow networks no longer fail.

## 0.0.6

- Requires `print3d_server_core` 0.0.13.

## 0.0.5

- Requires `print3d_server_core` 0.0.12.

## 0.0.4

- `uploadStream`: PrusaLink takes the file as the raw request body, so the
  stream is read into memory first; progress reports reading it.
- Requires `print3d_server_core` 0.0.11.

## 0.0.3

- Requires `print3d_server_core` 0.0.10.

## 0.0.2

- Requires `print3d_server_core` 0.0.9; the contract tests come from the
  new dev dependency `print3d_server_contract`.

## 0.0.1

- `PrusaLinkClient` for the PrusaLink API `/api/v1` (Buddy firmware):
  HTTP Digest login (`maker` and the printer password) or `X-Api-Key`,
  server info, the printer, files of all storages with slicer metadata and
  thumbnails, download, status (temperatures, progress, times) and live
  status by polling (PrusaLink has no WebSocket).
- `PrintServerControl`: start, pause, resume, cancel, upload (PUT, with
  optional start) and cameras with `snapshot`. PrusaLink has no G-code,
  temperature or fan endpoints; those calls throw `unsupported`.
- PrusaLink keeps no job history, so `jobHistory` is not offered.
- Contract tests with anonymised fixtures of PrusaLink 2.1 (MK4).
