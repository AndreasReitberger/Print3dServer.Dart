# Repetier Live Tester

Read-only Windows desktop tester for the local Repetier connector package.
The existing core and connector packages remain pure Dart.

## Run

From the repository root in PowerShell:

```powershell
cd apps\repetier_live_tester
flutter pub get
flutter run -d windows
```

Enter the Repetier server URL and API key in the app, then select **Connect**.
The URL is remembered in app preferences. The API key is stored only after a
successful connection, using `flutter_secure_storage`'s Windows-protected
storage (Windows DPAPI). Uncheck **Remember API key** to use it for the
current run only, or select **Forget saved key** to remove a previously
stored key. Remembering the key is checked by default on a new setup.

## Data exercised

- Server identity, both/all printers, and a live Repetier WebSocket status
  stream for each printer.
- Per-printer state, current file, progress bar, remaining time, and a
  five-minute temperature chart. Temperature samples are kept in memory from
  live status updates and reset when the app closes.
- Storage usage chart showing used, reserved, and available space.
- Webcam MJPEG streams rendered in-app with automatic reconnect; snapshots
  refresh every two seconds when a stream is not configured. URLs can also be
  opened in an external browser after an explicit confirmation.
- All listed files; expanding a file requests its slicer metadata and
  authenticated thumbnail.
- Recent print history and yearly monthly summary.
- Queue, messages, model groups, storage, external command definitions, web
  call definitions, GPIO state, and configured printer scripts.

The app does not expose printer controls, dismiss messages, execute external
commands or web calls, run scripts, change GPIO, upload/delete files, download
G-code or history reports, or request the unbounded console log.

HTTP connections require an explicit in-app confirmation. HTTP REST traffic
and `ws://` both expose the API key to network observers; Repetier also puts
the WebSocket key in the URL, which may be recorded by server/proxy logs. Use
HTTP only on a trusted network. Webcam stream URLs can also contain
credentials; in-app camera requests send the API key only to the configured
server and do not follow redirects, the app hides URL queries in its display,
and it asks before opening the URL externally. Repetier camera URLs advertised as `localhost`,
`127.0.0.1`, or another loopback address are rewritten to the configured
server hostname. Repetier's camera endpoints are built from the server
address, printer slug and configured camera position: `camjpg` for snapshots
and `cammjpg` for streams. The API key is included as `apikey` in these
webcam URLs; the UI redacts it and requires confirmation before opening a
snapshot or stream externally.

## Checks

```powershell
flutter analyze
flutter test
flutter build windows
```
