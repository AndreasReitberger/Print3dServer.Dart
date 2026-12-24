## 0.0.26

- `watch()` and `watchKlipper()` report Klipper's new state after a restart
  that ends in an error. Moonraker does not announce it, so the server is
  asked (`klippyCheckInterval`, 2 seconds) while Klipper is not connected or
  still starting.

## 0.0.25

- Relative webcam addresses (`/webcam/?action=stream`, the default of
  MainsailOS and FluiddPi) of a server with Moonraker's port 7125 or 7130
  point to the web server on the default port, not to Moonraker.

## 0.0.24

- `watch()` and `watchKlipper()` report a lost connection as `unreachable`
  error and go on with a fresh status after reconnecting.
- A silent server is asked for a sign of life (`liveCheckInterval`, 5
  seconds). Without an answer both streams report `unreachable` and end,
  for example after a power cut.

## 0.0.23

- Uploads may take up to 30 minutes instead of the request timeout, so large
  files on slow networks no longer fail.
- `sendGcode` waits up to one minute, because Moonraker answers only after
  Klipper has finished the script (for example homing).

## 0.0.22

- `fileListChanges(session)`: `notify_filelist_changed` as
  `MoonrakerFileListChange` (action, root, path, source of moves, size,
  modified).
- Update actions `upgrade({name})`, `recover(name, {hard})` and
  `rollback(name)` with a long request timeout (`updateTimeout`), and
  `updateResponses(session)` for `notify_update_response` progress.

## 0.0.21

- `KlipperHeater.canExtrude` (`can_extrude` of extruders) and
  `KlipperHeaterLimits.minExtrude` (`min_extrude_temp`).
- `setFilamentSensor(sensor, enabled:)` with `SET_FILAMENT_SENSOR`.

## 0.0.20

- `watchKlipper()`: live `KlipperStatus` over a session, subscribed to all
  objects of `KlipperObjects.subscription()` (toolhead with position and
  homed axes, speed and flow factor, heaters, sensors, fans, filament
  sensors). `watch()` shares its implementation and is unchanged.

## 0.0.19

- Requires `print3d_server_core` 0.0.13.

## 0.0.18

- Heater limits: `heaterLimits()` reads `min_temp` and `max_temp` of
  extruders, bed, generic heaters and temperature fans from
  `configfile.settings` (`KlipperHeaterLimits`, `accepts`).

## 0.0.17

- Temperature presets of Mainsail and Fluidd from Moonraker's database:
  `temperaturePresets()` (`MoonrakerTemperaturePreset`), `runPreset`.
- Spoolman: `spoolmanStatus()`, `setActiveSpool`, `spool(id)` and
  `spools()` through the proxy (`MoonrakerSpool`), streams
  `activeSpoolChanges` and `spoolmanConnectionChanges`.
- Announcements: `announcements()`, `dismissAnnouncement`,
  `announcementUpdates` (`MoonrakerAnnouncement`).

## 0.0.16

- Machine: `systemInfo()` (`MoonrakerSystemInfo`, service states),
  `procStats()` (`MoonrakerProcStats`), `restartService`,
  `temperatureStore()` (`MoonrakerTemperatureHistory`) for charts.
- Updates: `updateStatus()` and `refreshUpdates()` (`MoonrakerUpdateStatus`,
  `MoonrakerSoftware.hasUpdate`); update actions come later.
- Power devices: `powerDevices()`, `setPower` (`MoonrakerPowerDevice`,
  `MoonrakerPowerState`, `MoonrakerPowerAction`).
- Streams: `procStatChanges`, `serviceStateChanges`, `updateRefreshes`,
  `powerChanges`.

## 0.0.15

- Job queue: `jobQueue()`, `enqueue`, `dequeue`, `clearQueue`,
  `startQueue`, `pauseQueue`, `jumpQueue` (`MoonrakerJobQueue`,
  `MoonrakerQueuedJob`, `MoonrakerQueueState`) and
  `jobQueueChanges(session)` for `notify_job_queue_changed`
  (`MoonrakerJobQueueEvent`).

## 0.0.14

- Klipper control: `emergencyStop`, `hostRestart`, `firmwareRestart`,
  `home` (`KlipperAxis`), `moveToolhead` (inside `SAVE_GCODE_STATE`),
  `setSpeedFactor` (`M220`), `setFlowFactor` (`M221`), `setFan`
  (`SET_FAN_SPEED` for `fan_generic`).
- Macros: `macros()` with descriptions (`KlipperMacro`), `runMacro` with
  validated parameters.
- Console: `gcodeStore` (`KlipperGcodeLine`), `gcodeResponses(session)`;
  `queryEndstops`.

## 0.0.13

- History: `job(id)` reads one job, `deleteJob(id)` and `clearHistory()`
  remove jobs, `resetHistoryTotals()` sets the totals to zero,
  `historyChanges(session)` follows `notify_history_changed`
  (`MoonrakerHistoryEvent`, `MoonrakerHistoryAction`).

## 0.0.12

- Webcams carry uid, service, rotation, flips, target frame rate and
  aspect ratio.
- `webcam(id)` reads one webcam (also a disabled one), `testWebcam(id)`
  lets Moonraker check it, `webcamChanges(session)` follows
  `notify_webcams_changed`.
- Requires `print3d_server_core` 0.0.12.

## 0.0.11

- `uploadStream`: streamed multipart upload with progress and cancel.
- Requires `print3d_server_core` 0.0.11.

## 0.0.10

- File management in the `gcodes` root: `directory()` lists one folder
  (sub folders without hidden ones, files of all extensions, disk usage)
  as `MoonrakerDirectory`; `createDirectory`, `deleteDirectory` (optionally
  `force`), `deleteFile`, `move` and `copy`. Paths are relative to
  `gcodes`; paths with `.` or `..` segments are rejected.
- `metascan()` scans the metadata of a file again.
- `thumbnails()` lists the thumbnails of a file and `thumbnailBytes()`
  downloads a thumbnail (also those of `fileMetadata()`) with the client's
  authentication.

## 0.0.9

- Requires `print3d_server_core` 0.0.10.
- `PrinterStatus.message`: Klipper's message after a shutdown or startup
  error, otherwise `print_stats.message`; `Temperature.power` from the
  heaters' `power`.

## 0.0.8

- `KlippyState` (`disconnected`, `startup`, `ready`, `shutdown`, `error`)
  and `klippyStatus()`: Klippy's state with Klipper's message from
  `server/info` and `printer/info`.
- `MoonrakerStatus.klippyState` and `klippyMessage`: tracked from the
  subscription, a subscribed `webhooks` object and Klippy notifications;
  after `notify_klippy_shutdown` the session reads the shutdown message.
- `status()` and `watch()` subscribe to `webhooks` and report a Klipper
  shutdown or startup error as `PrinterState.error` (was `offline`); a
  disconnected or starting Klipper stays `offline`.

## 0.0.7

- `printerObjects()` lists Klipper's objects (`printer/objects/list`) as
  `KlipperObjects`: extruders, bed, generic heaters, temperature sensors,
  temperature fans, fans, filament sensors, output pins and macros, plus
  `subscription()` for a query or `MoonrakerSession.subscribe`.
- `KlipperStatus.fromObjects` reads merged object state into typed values
  (Klippy state and message, job, layers, progress, speed and flow factor,
  toolhead, heaters, sensors, fans, filament sensors);
  `klipperStatus()` queries it over REST.
- `status()` and `watch()` read all heaters and temperature sensors Klipper
  offers instead of only `extruder` and `heater_bed`. `watch()` lists the
  objects again when Klipper becomes ready.
- `setTemperature` sets `temperature_fan` targets with
  `SET_TEMPERATURE_FAN_TARGET` and rejects temperature sensors.
- `MoonrakerSession`: only the answer to the newest subscription is
  applied, so a new object set is never replaced by an older answer.

## 0.0.6

- `MoonrakerSession` (`MoonrakerClient.session()`): one persistent JSON-RPC
  connection over `/websocket` for calls (`call`), printer object
  subscriptions with merged status (`subscribe`, `status`) and all
  `notify_*` messages (`notifications`). Identifies with the API key or
  access token (logs in first and refreshes a rejected token once for
  `login` connections), fails pending calls when the connection is lost,
  and identifies and subscribes again after a reconnect, so `status`
  receives a fresh snapshot. Uses the pinned certificate of the
  connection.
- `watch()` runs on a `MoonrakerSession`: the identification is awaited
  before subscribing, and the status is read again after a reconnect.

## 0.0.5

- Requires `print3d_server_core` 0.0.9; the contract tests come from the
  new dev dependency `print3d_server_contract`.

## 0.0.4

- Implements `PrintServerControl`: `printer/print/start|pause|resume|cancel`,
  upload to `server/files/upload` (optionally printing), G-code via
  `printer/gcode/script`, temperatures via `SET_HEATER_TEMPERATURE` (heater
  names checked against G-code injection), fan via `M106`, webcams from
  `server/webcams/list`.

## 0.0.3

- `watch()` (capability `liveStatus`): JSON-RPC over `/websocket`,
  `server.connection.identify` (API key or access token),
  `printer.objects.subscribe`, merged `notify_status_update` changes;
  offline while Klipper is disconnected, resubscribes on
  `notify_klippy_ready`.

## 0.0.2

- `MoonrakerClient`: no auth (trusted clients), API key (`X-Api-Key`) or
  JWT login with refresh (`/access/login`, `/access/refresh_jwt`,
  `onTokensChanged`).
- Connection test (`/server/info`, `/printer/info`), printer state from
  `print_stats` (offline while Klipper is disconnected), files, metadata
  (print time, filament length/weight/type, slicer, nozzle, layer height,
  thumbnails), download, paged job history, `historyTotals()`, status with
  progress, remaining time and temperatures.
- Runs the contract suite against Moonraker v0.9 fixtures.

## 0.0.1

- Package structure.
