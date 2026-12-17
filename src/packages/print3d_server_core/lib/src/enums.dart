/// Supported print server software.
enum PrintServerType {
  /// OctoPrint (https://octoprint.org).
  octoprint,

  /// Moonraker, the API of Klipper (Mainsail, Fluidd, MainsailOS).
  moonraker,

  /// Repetier-Server (https://www.repetier-server.com).
  repetier,

  /// PrusaLink, the local API of Original Prusa printers
  /// (https://github.com/prusa3d/Prusa-Link-Web).
  prusaLink,

  /// Prusa Connect, the self-hosted printer server by Prusa Research
  /// (https://github.com/prusa3d/prusa-connect), not the cloud service.
  prusaConnect,
}

/// Features a connector can offer, see `PrintServerClient.capabilities`.
enum PrintServerCapability {
  /// Lists files stored on the server.
  files,

  /// Reads slicer metadata of a file (print time, filament usage).
  fileMetadata,

  /// Provides thumbnails embedded by the slicer.
  thumbnails,

  /// Reads the history of finished print jobs.
  jobHistory,

  /// Reads the current printer status.
  status,

  /// Streams status updates while listened to.
  liveStatus,

  /// Downloads files.
  download,

  /// Hosts more than one printer (for example Repetier-Server).
  multiplePrinters,

  /// Controls the printer (start, pause, cancel, temperatures). Optional.
  control,

  /// Provides webcam stream URIs. Optional.
  webcam,
}

/// How a connection authenticates.
enum PrintServerAuthKind {
  /// No authentication (trusted client or open server).
  none,

  /// A static API key.
  apiKey,

  /// User name and password, exchanged for a session or token.
  login,
}

/// Coarse state of a printer.
enum PrinterState {
  /// The server can reach the printer, nothing is printing.
  idle,

  /// A job is printing.
  printing,

  /// A job is paused.
  paused,

  /// The printer reports an error.
  error,

  /// The server cannot reach the printer.
  offline,

  /// The state could not be mapped.
  unknown,
}

/// Outcome of a print job.
enum PrintJobStatus {
  /// The job finished successfully.
  completed,

  /// The job was cancelled by a user.
  cancelled,

  /// The job failed (error, power loss, klippy shutdown, ...).
  failed,

  /// The job is still running or paused.
  inProgress,

  /// The status could not be mapped.
  unknown,
}
