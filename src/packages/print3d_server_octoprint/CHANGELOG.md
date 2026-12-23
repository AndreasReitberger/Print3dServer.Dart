## 0.0.11

- Uploads may take up to 30 minutes instead of the request timeout, so large
  files on slow networks no longer fail.

## 0.0.10

- `download` uses the transfer for large files of `ar_rest_api_client`, so
  the size limit for normal responses (0.0.11) does not apply to G-code.

## 0.0.9

- Requires `print3d_server_core` 0.0.13.

## 0.0.8

- The webcam carries rotation (`rotate90`), flips and aspect ratio.
- Requires `print3d_server_core` 0.0.12.

## 0.0.7

- `uploadStream`: streamed multipart upload with progress and cancel.
- Requires `print3d_server_core` 0.0.11.

## 0.0.6

- Requires `print3d_server_core` 0.0.10.
- `PrinterStatus.message`: OctoPrint's state text while the printer is in
  an error state.

## 0.0.5

- Requires `print3d_server_core` 0.0.9; the contract tests come from the
  new dev dependency `print3d_server_contract`.

## 0.0.4

- Implements `PrintServerControl`: job commands (`select` + `print`,
  `pause`/`resume`, `cancel`), upload to `api/files/local` (optionally
  printing), G-code via `api/printer/command`, temperatures for `toolN`,
  `bed`, `chamber`, fan via `M106`, webcam from `api/settings`.

## 0.0.3

- `watch()` (capability `liveStatus`): passive `/api/login` with the API
  key, push API over `/sockjs/websocket`, `current`/`history` messages with
  state, job, progress and the newest temperatures; `reauthRequired` is
  reported as unauthorized.

## 0.0.2

- `OctoPrintClient` (OctoPrint 1.10+): API key in `X-Api-Key`, connection
  test (`/api/version`, `/api/currentuser`), one printer with state from
  `/api/printer` (offline while disconnected), recursive file list,
  `gcodeAnalysis` metadata (print time, filament per tool, height),
  thumbnails of the PrusaSlicer Thumbnails plugin, download, status with
  progress and temperatures (`/api/printer`, `/api/job`).
- `OctoPrintAppKeys`: probe, request and poll the Application Keys flow.
- Job history and live status are not offered yet (`unsupported`).
- Runs the contract suite against OctoPrint 1.10 fixtures.

## 0.0.1

- Package structure.
