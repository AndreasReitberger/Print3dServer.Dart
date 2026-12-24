## 0.0.18

- `consoleLog()` works with Repetier-Server 2.0: it always sends `filter`
  (default 15, all lines), leaves out lines up to `start`, which 2.0 ignores,
  and reads the time of day from values like `Recv:13:05:30.168`.

## 0.0.17

- `quickCommands()`: the G-code commands configured for a printer in the
  server's web interface.
- Webcams report the configured `orientation` as `rotation`.

## 0.0.16

- Uploads may take up to 30 minutes instead of the request timeout, so large
  files on slow networks no longer fail.

## 0.0.15

- Build webcam URLs from the Repetier server address, printer slug and
  configured camera position; use `camjpg` for snapshots, `cammjpg` for
  streams, and the API key query parameter for authentication.

## 0.0.14

- Requires `print3d_server_core` 0.0.13.

## 0.0.13

- Repetier-only extras: `externalCommands()` and `runExternalCommand`,
  `webCalls()` and `executeWebCall` (URL and POST body stay on the
  server), `gpioPins()` (read-only), `script(name)` and `runScript`,
  `setShutdownAfterPrint`, and `consoleLog()` from `response`
  (`RepetierConsoleLog`, `RepetierConsoleLine`).

## 0.0.12

- Job queue: `jobQueue()` (`RepetierQueuedJob` with render images of the
  job), `startQueuedJob`, `removeQueuedJob`.
- Server messages: `messages()` (`RepetierMessage`) and `dismissMessage`,
  optionally continuing a printer that waits for the message.

## 0.0.11

- Job history (capability `jobHistory`) from `historyList`, newest first,
  paged by offset; without `printerId` for all printers.
- `history()` with the Repetier fields (`RepetierHistoryEntry`: costs,
  notes, user, estimated and pause time, report), `historySummary(year)`
  (`RepetierHistorySummary`), `deleteHistoryEntry` and `historyReport`
  (PDF, loaded with the API key header).
- The `status` codes 1 (finished) and 2 (aborted) are assumed until a
  recorded fixture confirms them.

## 0.0.10

- Manual control: `emergencyStop`, `home` (`RepetierAxis`), `move`
  (relative or absolute, speed in mm/s), `selectExtruder`,
  `setSpeedFactor`, `setFlowFactor` and `setFan` for a fan by index.
- `setTemperature` also sets chambers (`chamber`, `chamber<n>`).
- `printerState()` reads the extended state (`RepetierPrinterState`:
  position, homed axes, active extruder, factors, fans, layer, power,
  lights, door, shutdown after print, firmware).

## 0.0.9

- File management: `download` (capability `download`), `thumbnails` with
  the server-rendered images (`RepetierImageSize`) and `thumbnailBytes`,
  which loads them with the API key header instead of a key in the URL.
- `deleteFile` (`removeModel`), model groups (`modelGroups`,
  `createModelGroup`, `deleteModelGroup`, `moveToGroup`) and `freeSpace`
  (`RepetierDiskSpace`).

## 0.0.8

- Requires `print3d_server_core` 0.0.12.

## 0.0.7

- `uploadStream`: streamed multipart upload with progress and cancel.
- Requires `print3d_server_core` 0.0.11.

## 0.0.6

- Requires `print3d_server_core` 0.0.10.
- `Temperature.power` from the heaters' `output` (0 to 255).

## 0.0.5

- Requires `print3d_server_core` 0.0.9; the contract tests come from the
  new dev dependency `print3d_server_contract`.

## 0.0.4

- Implements `PrintServerControl`: `copyModel` with `autostart`,
  pause via `@pause`, `continueJob`, `stopJob`, model upload to
  `printer/model/<slug>`, G-code via `send`, `setExtruderTemperature`,
  `setBedTemperature`, `setFanSpeed`, webcams from `getPrinterConfig`.

## 0.0.3

- `watch()` (capability `liveStatus`): WebSocket `/socket/` (API key as
  `apikey` query parameter, browsers cannot send handshake headers),
  `listPrinter` every `liveStatusInterval` (default 3 s) and after job
  events, `stateList` for temperatures.

## 0.0.2

- `RepetierClient`: API key in the `x-api-key` header (never in the
  query), connection test (`/printer/info` plus `/printer/list` to check
  the key), printers with online state, models per printer with groups,
  print time, filament per extruder and `/dyn/render_image` thumbnails,
  status with progress, remaining time and temperatures (`stateList`).
- Repetier error bodies (`{"error": "Authorization required"}`) become
  `PrintServerException`s.
- Job history, download and live status are not offered yet.
- Runs the contract suite against Repetier-Server 1.4 fixtures.

## 0.0.1

- Package structure.
