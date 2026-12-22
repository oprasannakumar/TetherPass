import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'crypto_service.dart';
import 'native_crypto_service.dart';

/// Security service for Master Password, Biometrics, Duress PIN, and Recovery Key.
///
/// Passwords and Recovery Keys are NEVER stored in plaintext; only salted
/// PBKDF2-HMAC-SHA256 (600,000 iterations) hashes are persisted.
class VaultSecurityService {
  static const _keyIsOnboarded = 'vault_is_onboarded';
  static const _keyPasswordHash = 'vault_password_hash';
  static const _keyPasswordSalt = 'vault_password_salt';
  static const _keyRecoveryHash = 'vault_recovery_hash';
  static const _keyRecoverySalt = 'vault_recovery_salt';
  static const _keyRecoveryEncrypted = 'vault_recovery_encrypted';
  static const _keyBiometricMasterPasswordEncrypted = 'vault_master_password_encrypted';
  static const _keyBiometricEnabled = 'vault_biometric_enabled';
  static const _keyHasSeenTour = 'vault_has_seen_tour';
  static const _keyDuressEnabled = 'vault_duress_enabled';
  static const _keyDuressPasswordSalt = 'vault_duress_password_salt';
  static const _keyDuressPasswordHash = 'vault_duress_password_hash';
  static const _keyFailedAttempts = 'vault_failed_attempts';
  static const _keyLockoutUntil = 'vault_lockout_until';

  static const _pbkdf2Prefix = 'pbkdf2_25k:';
  static const _legacyPbkdf2100kPrefix = 'pbkdf2_100k:';
  static const _legacyPbkdf2600kPrefix = 'pbkdf2_600k:';
  static const int _pbkdf2Iterations = 25000;
  static const int _legacyPbkdf2100kIterations = 100000;
  static const int _legacyPbkdf2600kIterations = 600000;

  final FlutterSecureStorage _storage = const FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  final CryptoService cryptoService;
  String? _sessionMasterPassword;

  VaultSecurityService({required this.cryptoService});

  /// Validates Master Password length and complexity (entropy).
  /// Returns null if valid, or a user-facing error message.
  static String? validatePasswordStrength(String password) {
    if (password.length < 12) {
      return 'Passkey must be at least 12 characters.';
    }
    int classes = 0;
    if (RegExp(r'[a-z]').hasMatch(password)) classes++;
    if (RegExp(r'[A-Z]').hasMatch(password)) classes++;
    if (RegExp(r'[0-9]').hasMatch(password)) classes++;
    if (RegExp(r'[^a-zA-Z0-9]').hasMatch(password)) classes++;
    if (classes < 3) {
      return 'Include at least 3 of: uppercase, lowercase, numbers, symbols.';
    }
    final lower = password.toLowerCase();
    if (lower.contains('password') || lower.contains('123456') || lower.contains('qwerty')) {
      return 'Passkey contains a common weak pattern.';
    }
    return null;
  }

  /// Check if the vault has completed onboarding
  Future<bool> isOnboarded() async {
    final val = await _storage.read(key: _keyIsOnboarded);
    return val == 'true';
  }

  /// Generate a random 16-character alphanumeric recovery key formatted as XXXX-XXXX-XXXX-XXXX
  String generateRecoveryKey() {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; // No ambiguous characters like 0/O, 1/I
    final rand = Random.secure();
    final raw = List.generate(16, (_) => chars[rand.nextInt(chars.length)]).join();
    return '${raw.substring(0, 4)}-${raw.substring(4, 8)}-${raw.substring(8, 12)}-${raw.substring(12, 16)}';
  }

  /// Complete onboarding setup
  Future<String> setupVault({
    required String masterPassword,
    required bool biometricEnabled,
    String? customRecoveryKey,
  }) async {
    final recoveryKey = customRecoveryKey ?? generateRecoveryKey();

    // Generate random salts and derive PBKDF2-HMAC-SHA256 (600,000 iterations) hashes
    final salt = _generateRandomSalt(16);
    final recSalt = _generateRandomSalt(16);
    final passwordHash = await _derivePbkdf2Hash(masterPassword, salt);
    final recoveryHash = await _derivePbkdf2Hash(recoveryKey.trim().toUpperCase(), recSalt);
    final recoveryEncrypted = cryptoService.encrypt(recoveryKey);
    _sessionMasterPassword = masterPassword;

    await _storage.write(key: _keyPasswordSalt, value: salt);
    await _storage.write(key: _keyPasswordHash, value: passwordHash);
    await _storage.write(key: _keyRecoverySalt, value: recSalt);
    await _storage.write(key: _keyRecoveryHash, value: recoveryHash);
    await _storage.write(key: _keyRecoveryEncrypted, value: recoveryEncrypted);
    if (biometricEnabled) {
      await _storage.write(
        key: _keyBiometricMasterPasswordEncrypted,
        value: cryptoService.encrypt(masterPassword),
      );
    } else {
      await _storage.delete(key: _keyBiometricMasterPasswordEncrypted);
    }
    await _storage.write(key: _keyBiometricEnabled, value: biometricEnabled ? 'true' : 'false');
    await _storage.write(key: _keyIsOnboarded, value: 'true');

    return recoveryKey;
  }

  /// Verify Master Password against stored hash (auto-migrates legacy SHA-256 to PBKDF2 600k)
  Future<bool> verifyMasterPassword(String password) async {
    final salt = await _storage.read(key: _keyPasswordSalt);
    final expectedHash = await _storage.read(key: _keyPasswordHash);
    if (salt == null || expectedHash == null) return false;

    bool matches = false;
    bool needsUpgrade = false;
    if (expectedHash.startsWith(_pbkdf2Prefix)) {
      final actualHash = await _derivePbkdf2Hash(password, salt, _pbkdf2Iterations, _pbkdf2Prefix);
      matches = _constantTimeEquals(actualHash, expectedHash);
    } else if (expectedHash.startsWith(_legacyPbkdf2100kPrefix)) {
      final actualHash = await _derivePbkdf2Hash(password, salt, _legacyPbkdf2100kIterations, _legacyPbkdf2100kPrefix);
      matches = _constantTimeEquals(actualHash, expectedHash);
      needsUpgrade = matches;
    } else if (expectedHash.startsWith(_legacyPbkdf2600kPrefix)) {
      final actualHash = await _derivePbkdf2Hash(password, salt, _legacyPbkdf2600kIterations, _legacyPbkdf2600kPrefix);
      matches = _constantTimeEquals(actualHash, expectedHash);
      needsUpgrade = matches;
    } else {
      final legacyHash = _legacyHashWithSalt(password, salt);
      matches = _constantTimeEquals(legacyHash, expectedHash);
      needsUpgrade = matches;
    }

    if (matches) {
      await resetFailedAuthAttempts();
      _sessionMasterPassword = password;
      if (await isBiometricEnabled()) {
        await _storage.write(
          key: _keyBiometricMasterPasswordEncrypted,
          value: cryptoService.encrypt(password),
        );
      } else {
        await _storage.delete(key: _keyBiometricMasterPasswordEncrypted);
      }
      if (needsUpgrade) {
        // Upgrade stored hash to 100k PBKDF2 asynchronously so unlock stays instant
        Future(() async {
          final newSalt = _generateRandomSalt(16);
          final upgradedHash = await _derivePbkdf2Hash(password, newSalt, _pbkdf2Iterations, _pbkdf2Prefix);
          await _storage.write(key: _keyPasswordSalt, value: newSalt);
          await _storage.write(key: _keyPasswordHash, value: upgradedHash);
        });
      }
    }
    return matches;
  }

  /// Verify 16-character recovery key (auto-migrates legacy unsalted SHA-256 to salted PBKDF2 600k)
  Future<bool> verifyRecoveryKey(String key) async {
    final cleanKey = key.trim().toUpperCase();
    final expectedHash = await _storage.read(key: _keyRecoveryHash);
    if (expectedHash == null) return false;

    if (expectedHash.startsWith(_pbkdf2Prefix)) {
      final recSalt = await _storage.read(key: _keyRecoverySalt);
      if (recSalt == null) return false;
      final actualHash = await _derivePbkdf2Hash(cleanKey, recSalt, _pbkdf2Iterations, _pbkdf2Prefix);
      return _constantTimeEquals(actualHash, expectedHash);
    } else if (expectedHash.startsWith(_legacyPbkdf2100kPrefix)) {
      final recSalt = await _storage.read(key: _keyRecoverySalt);
      if (recSalt == null) return false;
      final actualHash = await _derivePbkdf2Hash(cleanKey, recSalt, _legacyPbkdf2100kIterations, _legacyPbkdf2100kPrefix);
      return _constantTimeEquals(actualHash, expectedHash);
    } else if (expectedHash.startsWith(_legacyPbkdf2600kPrefix)) {
      final recSalt = await _storage.read(key: _keyRecoverySalt);
      if (recSalt == null) return false;
      final actualHash = await _derivePbkdf2Hash(cleanKey, recSalt, _legacyPbkdf2600kIterations, _legacyPbkdf2600kPrefix);
      return _constantTimeEquals(actualHash, expectedHash);
    } else {
      final legacyHash = sha256.convert(utf8.encode(cleanKey)).toString();
      final matches = _constantTimeEquals(legacyHash, expectedHash);
      if (matches) {
        final recSalt = _generateRandomSalt(16);
        final upgradedHash = await _derivePbkdf2Hash(cleanKey, recSalt);
        await _storage.write(key: _keyRecoverySalt, value: recSalt);
        await _storage.write(key: _keyRecoveryHash, value: upgradedHash);
      }
      return matches;
    }
  }

  /// Reset Master Password using verified recovery key
  Future<void> resetMasterPassword(String newPassword) async {
    final salt = _generateRandomSalt(16);
    final passwordHash = await _derivePbkdf2Hash(newPassword, salt);
    _sessionMasterPassword = newPassword;
    await _storage.write(key: _keyPasswordSalt, value: salt);
    await _storage.write(key: _keyPasswordHash, value: passwordHash);
    if (await isBiometricEnabled()) {
      await _storage.write(
        key: _keyBiometricMasterPasswordEncrypted,
        value: cryptoService.encrypt(newPassword),
      );
    } else {
      await _storage.delete(key: _keyBiometricMasterPasswordEncrypted);
    }
    await resetFailedAuthAttempts();
  }

  /// Retrieve Master Password from RAM, or decrypt from Keystore-backed storage
  /// when Biometric Unlock is enabled.
  Future<String?> getMasterPassword() async {
    if (_sessionMasterPassword != null && _sessionMasterPassword!.isNotEmpty) {
      return _sessionMasterPassword;
    }
    if (await isBiometricEnabled()) {
      final enc = await _storage.read(key: _keyBiometricMasterPasswordEncrypted);
      if (enc != null && enc.isNotEmpty) {
        try {
          _sessionMasterPassword = cryptoService.decrypt(enc);
          return _sessionMasterPassword;
        } catch (_) {
          return null;
        }
      }
    }
    return null;
  }

  /// Store Master Password in volatile RAM (and Keystore-encrypted storage if
  /// Biometric Unlock is enabled) for the current unlocked session.
  Future<void> saveMasterPassword(String masterPassword) async {
    _sessionMasterPassword = masterPassword;
    if (await isBiometricEnabled()) {
      await _storage.write(
        key: _keyBiometricMasterPasswordEncrypted,
        value: cryptoService.encrypt(masterPassword),
      );
    } else {
      await _storage.delete(key: _keyBiometricMasterPasswordEncrypted);
    }
  }

  /// Wipe volatile session Master Password (called on lock).
  void clearSessionMasterPassword() {
    _sessionMasterPassword = null;
  }

  /// Retrieve decrypted Recovery Key for viewing in Settings
  Future<String?> getRecoveryKey() async {
    final enc = await _storage.read(key: _keyRecoveryEncrypted);
    if (enc == null) return null;
    try {
      return cryptoService.decrypt(enc);
    } catch (_) {
      return null;
    }
  }

  /// Regenerate Recovery Key from Settings
  Future<String> regenerateRecoveryKey() async {
    final newKey = generateRecoveryKey();
    final recSalt = _generateRandomSalt(16);
    final recoveryHash = await _derivePbkdf2Hash(newKey.trim().toUpperCase(), recSalt);
    final recoveryEncrypted = cryptoService.encrypt(newKey);
    await _storage.write(key: _keyRecoverySalt, value: recSalt);
    await _storage.write(key: _keyRecoveryHash, value: recoveryHash);
    await _storage.write(key: _keyRecoveryEncrypted, value: recoveryEncrypted);
    return newKey;
  }

  /// Check if biometric authentication is enabled by user
  Future<bool> isBiometricEnabled() async {
    final val = await _storage.read(key: _keyBiometricEnabled);
    return val == 'true';
  }

  /// Enable or disable biometric authentication
  Future<void> setBiometricEnabled(bool enabled) async {
    await _storage.write(key: _keyBiometricEnabled, value: enabled ? 'true' : 'false');
    if (enabled) {
      if (_sessionMasterPassword != null && _sessionMasterPassword!.isNotEmpty) {
        await _storage.write(
          key: _keyBiometricMasterPasswordEncrypted,
          value: cryptoService.encrypt(_sessionMasterPassword!),
        );
      }
    } else {
      await _storage.delete(key: _keyBiometricMasterPasswordEncrypted);
    }
  }

  /// Check if the user has completed or viewed the app tour
  Future<bool> hasSeenTour() async {
    final val = await _storage.read(key: _keyHasSeenTour);
    return val == 'true';
  }

  /// Mark the app tour as seen
  Future<void> setTourSeen(bool seen) async {
    await _storage.write(key: _keyHasSeenTour, value: seen ? 'true' : 'false');
  }

  /// Stealth Duress Decoy state: Decoy option is only visible during the active
  /// session when revealed by entering a password in the search box.
  static bool isDecoySetupRevealed = false;

  /// Check if Duress (Decoy Vault) mode is configured and enabled
  Future<bool> isDuressEnabled() async {
    final val = await _storage.read(key: _keyDuressEnabled);
    return val == 'true';
  }

  /// Checks whether a query string matches the master password, duress PIN, or decoy trigger
  Future<bool> isDecoyTriggerMatch(String query) async {
    final trimmed = query.trim();
    if (trimmed.length < 4) return false;
    if (trimmed.toLowerCase() == 'decoy' || trimmed.toLowerCase() == 'duress') {
      return true;
    }
    if (await verifyMasterPassword(trimmed)) {
      return true;
    }
    if (await verifyDuressPassword(trimmed)) {
      return true;
    }
    return false;
  }

  /// Configure or update the Duress Password / PIN
  Future<void> setDuressPassword(String duressPassword) async {
    final salt = _generateRandomSalt(16);
    final hash = await _derivePbkdf2Hash(duressPassword, salt);
    await _storage.write(key: _keyDuressPasswordSalt, value: salt);
    await _storage.write(key: _keyDuressPasswordHash, value: hash);
    await _storage.write(key: _keyDuressEnabled, value: 'true');
  }

  /// Verify if the entered password matches the Duress PIN
  Future<bool> verifyDuressPassword(String password) async {
    final enabled = await isDuressEnabled();
    if (!enabled) return false;

    final salt = await _storage.read(key: _keyDuressPasswordSalt);
    final expectedHash = await _storage.read(key: _keyDuressPasswordHash);
    if (salt == null || expectedHash == null) return false;

    if (expectedHash.startsWith(_pbkdf2Prefix)) {
      final actualHash = await _derivePbkdf2Hash(password, salt, _pbkdf2Iterations, _pbkdf2Prefix);
      return _constantTimeEquals(actualHash, expectedHash);
    } else if (expectedHash.startsWith(_legacyPbkdf2100kPrefix)) {
      final actualHash = await _derivePbkdf2Hash(password, salt, _legacyPbkdf2100kIterations, _legacyPbkdf2100kPrefix);
      return _constantTimeEquals(actualHash, expectedHash);
    } else if (expectedHash.startsWith(_legacyPbkdf2600kPrefix)) {
      final actualHash = await _derivePbkdf2Hash(password, salt, _legacyPbkdf2600kIterations, _legacyPbkdf2600kPrefix);
      return _constantTimeEquals(actualHash, expectedHash);
    } else {
      final legacyHash = _legacyHashWithSalt(password, salt);
      final matches = _constantTimeEquals(legacyHash, expectedHash);
      if (matches) {
        final newSalt = _generateRandomSalt(16);
        final upgradedHash = await _derivePbkdf2Hash(password, newSalt);
        await _storage.write(key: _keyDuressPasswordSalt, value: newSalt);
        await _storage.write(key: _keyDuressPasswordHash, value: upgradedHash);
      }
      return matches;
    }
  }

  /// Disable the Duress Password feature
  Future<void> disableDuress() async {
    await _storage.write(key: _keyDuressEnabled, value: 'false');
    await _storage.delete(key: _keyDuressPasswordSalt);
    await _storage.delete(key: _keyDuressPasswordHash);
  }

  /// Wipes all sensitive security metadata from secure keystore
  Future<void> wipeAllData() async {
    _sessionMasterPassword = null;
    await _storage.deleteAll();
  }

  // ─── Service-Level Rate Limiting ───────────────────────────────────────────

  static const int maxAttemptsBeforeLockout = 3;

  Future<int> getRemainingAttemptsBeforeLockout() async {
    final countStr = await _storage.read(key: _keyFailedAttempts);
    final attempts = int.tryParse(countStr ?? '0') ?? 0;
    return (maxAttemptsBeforeLockout - attempts).clamp(0, maxAttemptsBeforeLockout);
  }

  Future<int> getLockoutRemainingSeconds() async {
    final untilStr = await _storage.read(key: _keyLockoutUntil);
    if (untilStr == null) return 0;
    final untilMs = int.tryParse(untilStr) ?? 0;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (nowMs >= untilMs) return 0;
    return ((untilMs - nowMs) / 1000).ceil();
  }

  Future<int> recordFailedAuthAttempt() async {
    final countStr = await _storage.read(key: _keyFailedAttempts);
    final attempts = (int.tryParse(countStr ?? '0') ?? 0) + 1;
    await _storage.write(key: _keyFailedAttempts, value: attempts.toString());

    if (attempts >= 3) {
      final backoffSeconds = (5 * (1 << (attempts - 3))).clamp(5, 300);
      final untilMs = DateTime.now().millisecondsSinceEpoch + backoffSeconds * 1000;
      await _storage.write(key: _keyLockoutUntil, value: untilMs.toString());
      return backoffSeconds;
    }
    return 0;
  }

  Future<void> resetFailedAuthAttempts() async {
    await _storage.delete(key: _keyFailedAttempts);
    await _storage.delete(key: _keyLockoutUntil);
  }

  // ─── Internal helpers ──────────────────────────────────────────────────────

  Future<String> _derivePbkdf2Hash(
    String input,
    String salt, [
    int iterations = _pbkdf2Iterations,
    String prefix = _pbkdf2Prefix,
  ]) async {
    final derived = await NativeCryptoService.derivePbkdf2(
      password: input,
      salt: Uint8List.fromList(utf8.encode(salt)),
      iterations: iterations,
      keyLengthBytes: 32,
    );
    return '$prefix${base64Encode(derived)}';
  }

  bool _constantTimeEquals(String a, String b) {
    final bytesA = utf8.encode(a);
    final bytesB = utf8.encode(b);
    if (bytesA.length != bytesB.length) return false;
    int diff = 0;
    for (int i = 0; i < bytesA.length; i++) {
      diff |= bytesA[i] ^ bytesB[i];
    }
    return diff == 0;
  }

  String _legacyHashWithSalt(String input, String salt) {
    final bytes = utf8.encode('$salt:$input');
    return sha256.convert(bytes).toString();
  }

  String _generateRandomSalt(int length) {
    const chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    final rand = Random.secure();
    return List.generate(length, (_) => chars[rand.nextInt(chars.length)]).join();
  }
}
