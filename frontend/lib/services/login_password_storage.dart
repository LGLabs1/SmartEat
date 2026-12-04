import 'package:flutter_secure_storage/flutter_secure_storage.dart';

abstract interface class LoginPasswordStorage {
  Future<String?> readPassword();
  Future<void> savePassword(String password);
  Future<void> clearPassword();
}

class SecureLoginPasswordStorage implements LoginPasswordStorage {
  const SecureLoginPasswordStorage({
    FlutterSecureStorage storage = _defaultStorage,
  }) : _storage = storage;

  static const _passwordKey = 'smarteat_saved_login_password';
  static const _defaultStorage = FlutterSecureStorage(
    aOptions: AndroidOptions(
      resetOnError: true,
      sharedPreferencesName: 'SmartEatLoginCredentials',
    ),
    webOptions: WebOptions(
      dbName: 'SmartEatLoginCredentials',
      publicKey: 'SmartEatLoginCredentials',
    ),
  );

  final FlutterSecureStorage _storage;

  @override
  Future<String?> readPassword() => _storage.read(key: _passwordKey);

  @override
  Future<void> savePassword(String password) =>
      _storage.write(key: _passwordKey, value: password);

  @override
  Future<void> clearPassword() => _storage.delete(key: _passwordKey);
}
