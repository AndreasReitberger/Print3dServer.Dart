import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

final class SavedSettings {
  const SavedSettings({this.url, this.apiKey});

  final String? url;
  final String? apiKey;
}

abstract interface class TesterSettingsStore {
  Future<SavedSettings> read();

  Future<void> saveUrl(String url);

  Future<void> saveApiKey(String apiKey);

  Future<void> forgetApiKey();
}

final class SettingsStore implements TesterSettingsStore {
  SettingsStore({
    SharedPreferencesAsync? preferences,
    FlutterSecureStorage? secureStorage,
  }) : _preferences = preferences ?? SharedPreferencesAsync(),
       _secureStorage = secureStorage ?? const FlutterSecureStorage();

  static const _urlKey = 'repetier_server_url';
  static const _apiKeyName = 'repetier_server_api_key';

  final SharedPreferencesAsync _preferences;
  final FlutterSecureStorage _secureStorage;

  @override
  Future<SavedSettings> read() async => SavedSettings(
    url: await _preferences.getString(_urlKey),
    apiKey: await _secureStorage.read(key: _apiKeyName),
  );

  @override
  Future<void> saveUrl(String url) => _preferences.setString(_urlKey, url);

  @override
  Future<void> saveApiKey(String apiKey) =>
      _secureStorage.write(key: _apiKeyName, value: apiKey);

  @override
  Future<void> forgetApiKey() => _secureStorage.delete(key: _apiKeyName);
}
