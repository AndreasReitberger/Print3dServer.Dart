import 'package:print3d_server_core/src/enums.dart';

/// Stored connection settings of a print server, without secrets.
///
/// Apps persist this (for example in a database) and keep the matching
/// [PrintServerCredentials] in secure storage.
final class ServerConnection {
  /// Creates connection settings.
  const new({
    required this.id,
    required this.type,
    required this.name,
    required this.baseUri,
    this.authKind = PrintServerAuthKind.none,
    this.username,
    this.pinnedCertificateSha256,
  });

  /// Reads settings written by [toJson].
  factory fromJson(Map<String, dynamic> json) => ServerConnection(
    id: json['id'] as String,
    type: PrintServerType.values.byName(json['type'] as String),
    name: json['name'] as String,
    baseUri: Uri.parse(json['baseUri'] as String),
    authKind: PrintServerAuthKind.values.byName(
      json['authKind'] as String? ?? PrintServerAuthKind.none.name,
    ),
    username: json['username'] as String?,
    pinnedCertificateSha256: json['pinnedCertificateSha256'] as String?,
  );

  /// Stable id chosen by the app.
  final String id;

  /// Server software.
  final PrintServerType type;

  /// Display name.
  final String name;

  /// Base URI, for example `http://octopi.local` or `http://10.0.0.5:7125`.
  final Uri baseUri;

  /// How the connection authenticates.
  final PrintServerAuthKind authKind;

  /// User name for [PrintServerAuthKind.login] (not secret).
  final String? username;

  /// SHA-256 fingerprint of a trusted self-signed certificate (hex), if any.
  final String? pinnedCertificateSha256;

  /// JSON for persistence; contains no secrets.
  Map<String, dynamic> toJson() => {
    'id': id,
    'type': type.name,
    'name': name,
    'baseUri': baseUri.toString(),
    'authKind': authKind.name,
    'username': ?username,
    'pinnedCertificateSha256': ?pinnedCertificateSha256,
  };

  /// Returns a copy with the given fields replaced.
  ServerConnection copyWith({
    String? name,
    Uri? baseUri,
    PrintServerAuthKind? authKind,
    String? username,
    String? pinnedCertificateSha256,
  }) => ServerConnection(
    id: id,
    type: type,
    name: name ?? this.name,
    baseUri: baseUri ?? this.baseUri,
    authKind: authKind ?? this.authKind,
    username: username ?? this.username,
    pinnedCertificateSha256:
        pinnedCertificateSha256 ?? this.pinnedCertificateSha256,
  );

  @override
  String toString() => 'ServerConnection($id, ${type.name}, $baseUri)';
}

/// Secrets of a connection. Keep them in secure storage, never in logs.
final class PrintServerCredentials {
  /// Creates credentials; unused fields stay `null`.
  const new({this.apiKey, this.password, this.token, this.refreshToken});

  /// No secrets (for [PrintServerAuthKind.none]).
  static const none = PrintServerCredentials();

  /// API key for [PrintServerAuthKind.apiKey].
  final String? apiKey;

  /// Password for [PrintServerAuthKind.login].
  final String? password;

  /// Access token from a previous login, if the server issues one.
  final String? token;

  /// Refresh token from a previous login, if the server issues one.
  final String? refreshToken;

  @override
  String toString() => 'PrintServerCredentials(redacted)';
}
