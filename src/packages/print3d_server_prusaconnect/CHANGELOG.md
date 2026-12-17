## 0.0.2

- App pairing (OAuth 2.0 device authorization grant, RFC 8628):
  `PrusaConnectPairing.request(appName, scopes:)` returns the code to show
  and the approval page (`PrusaConnectPairingRequest`),
  `waitForApproval` polls at the server's interval (slowing down when asked)
  and returns the `PrusaConnectCredential` (token, expiry, scopes). Denied,
  expired and unknown pairings end with `forbidden`, `timeout` and
  `notFound`; a `RestCancelToken` cancels the wait.
- `PrusaConnectScope` (`read`, `operate`, `administer`).

## 0.0.1

- `PrusaConnectClient` for Prusa Connect, the self-hosted printer server by
  Prusa Research (API `/api/v1`, tested with 0.1.0-beta.4): an API
  credential as bearer token (`credentials.token` or `credentials.apiKey`),
  server info, every printer that dialled in (`multiplePrinters`), print
  files of the server storages with slicer metadata (print time, filament
  per tool, layer height, nozzle, thumbnails), download, job history across
  the fleet or per printer with filament used and print time from the stored
  `job.settled` events, status (job, progress, times, nozzle, bed and
  chamber temperatures) and live status by polling.
- Contract tests with fixtures recorded from the Prusa Connect demo
  (simulated printers), anonymised.
