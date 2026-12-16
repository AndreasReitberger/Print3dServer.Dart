/// State of Klippy, the Klipper host process, as Moonraker sees it.
enum KlippyState {
  /// Moonraker is not connected to Klippy (Klipper not running).
  disconnected,

  /// Klippy is starting.
  startup,

  /// Klippy is ready for commands.
  ready,

  /// Klippy shut down, for example after an emergency stop or a critical
  /// error during operation; a firmware restart is needed.
  shutdown,

  /// Klippy failed to start, for example because of a configuration
  /// error.
  error,

  /// The state is not known (yet) or could not be mapped.
  unknown;

  /// The state for Moonraker's [name] (`klippy_state`, `webhooks.state`).
  static KlippyState fromName(Object? name) => switch (name) {
    'disconnected' => disconnected,
    'startup' => startup,
    'ready' => ready,
    'shutdown' => shutdown,
    'error' => error,
    _ => unknown,
  };

  /// Whether Klippy reports a failure that needs a restart.
  bool get isFailure => this == shutdown || this == error;
}

/// Klippy state with the message Klipper reports for it.
final class KlippyStatus {
  /// Creates a status.
  const new({required this.state, this.message});

  /// Current state.
  final KlippyState state;

  /// Klipper's message for the state (`state_message`), for example the
  /// reason of a shutdown; `null` if there is none.
  final String? message;

  @override
  String toString() => 'KlippyStatus(${state.name})';
}
