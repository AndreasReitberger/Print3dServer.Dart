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
