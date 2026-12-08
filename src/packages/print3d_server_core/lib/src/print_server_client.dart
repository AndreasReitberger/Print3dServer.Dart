import 'dart:typed_data';

import 'package:print3d_server_core/src/connection.dart';
import 'package:print3d_server_core/src/enums.dart';
import 'package:print3d_server_core/src/exceptions.dart';
import 'package:print3d_server_core/src/models.dart';

/// Read access to a print server, implemented once per server software.
///
/// Calls throw [PrintServerException]. A call whose capability is not in
/// [capabilities] throws [PrintServerException.unsupported]. Where a call
/// takes a `printerId`, `null` means the only (or first) printer.
abstract interface class PrintServerClient {
  /// The connection this client talks to.
  ServerConnection get connection;

  /// Server software.
  PrintServerType get type;

  /// Features this connector offers for this server.
  Set<PrintServerCapability> get capabilities;

  /// Checks reachability and credentials and returns server details.
  Future<ServerInfo> testConnection();

  /// Printers managed by the server.
  Future<List<RemotePrinter>> printers();

  /// Files stored on the server.
  Future<List<RemoteFile>> files({String? printerId});

  /// Slicer metadata of [file], or `null` if the server has none.
  Future<SlicedFileMetadata?> fileMetadata(RemoteFile file);

  /// Finished and running jobs, newest first.
  ///
  /// [since] limits the history to jobs started after it; [cursor] comes
  /// from the previous [Page.nextCursor].
  Future<Page<PrintJob>> jobHistory({
    String? printerId,
    DateTime? since,
    int limit = 50,
    String? cursor,
  });

  /// Current status of a printer.
  Future<PrinterStatus> status({String? printerId});

  /// Status updates while listened to (capability `liveStatus`).
  ///
  /// Cancelling the subscription closes the underlying connection.
  Stream<PrinterStatus> watch({String? printerId});

  /// Downloads [file] (capability `download`).
  Future<Uint8List> download(RemoteFile file);

  /// Releases connections. The client must not be used afterwards.
  Future<void> close();
}

/// Creates a client for a connection; registered per [PrintServerType].
typedef PrintServerClientFactory = PrintServerClient Function(
  ServerConnection connection,
  PrintServerCredentials credentials,
);

/// Maps server types to connector factories.
///
/// Apps register the connectors they depend on, for example
/// `registry.register(PrintServerType.moonraker, MoonrakerClient.new)`.
final class PrintServerRegistry {
  final _factories = <PrintServerType, PrintServerClientFactory>{};

  /// Registers (or replaces) the factory for [type].
  void register(PrintServerType type, PrintServerClientFactory factory) =>
      _factories[type] = factory;

  /// Server types with a registered connector.
  Set<PrintServerType> get supportedTypes => _factories.keys.toSet();

  /// Creates a client for [connection].
  ///
  /// Throws a [PrintServerException] of kind `unsupported` if no connector
  /// is registered for its type.
  PrintServerClient create(
    ServerConnection connection, [
    PrintServerCredentials credentials = PrintServerCredentials.none,
  ]) {
    final factory = _factories[connection.type];
    if (factory == null) {
      throw PrintServerException(
        PrintServerErrorKind.unsupported,
        message: 'No connector registered for ${connection.type.name}',
      );
    }
    return factory(connection, credentials);
  }
}
