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
