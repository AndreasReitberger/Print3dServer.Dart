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
