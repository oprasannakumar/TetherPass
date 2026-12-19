import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:pointycastle/export.dart' as pc;
import '../models/vault_item.dart';
import 'native_crypto_service.dart';

class MasterPasswordRequiredException implements Exception {
  final String payload;
  const MasterPasswordRequiredException(this.payload);
  @override
  String toString() => 'Master Password or Recovery Key required to decrypt this cloud backup.';
}

/// Service to generate and restore password- and recovery-key-protected offline vault backups.
/// Uses envelope AES-256 encryption with PBKDF2 (HMAC-SHA256) key derivation.
class SecureBackupExportService {
  SecureBackupExportService._();

  static const String _magicHeaderV3 = 'TETHERPASS_SECURE_BACKUP_V3';
  static const String _magicHeaderV2 = 'TETHERPASS_SECURE_BACKUP_V2';
  static const String _magicHeaderV1 = 'TETHERPASS_SECURE_BACKUP_V1';
  static const String _legacyMagicHeader = 'CARDVAULT_SECURE_BACKUP_V1';
  static const int _pbkdf2Iterations = 600000;

  /// Generates a protected, encrypted backup file payload from [items].
  /// Encrypted with [userPassword] and optionally wrapped with [recoveryKey]
  /// so either can decrypt the backup if the user ever forgets their master password.
  static String exportVaultWithPassword({
    required List<VaultItem> items,
    required String userPassword,
    String? recoveryKey,
  }) {
    if (userPassword.length < 12) {
      throw ArgumentError('Password must be at least 12 characters long.');
    }

    final rawJson = jsonEncode({
      'version': 3,
      'exported_at': DateTime.now().toIso8601String(),
      'item_count': items.length,
      'items': items.map((e) => e.toMap()).toList(),
    });

    // 1. Generate random 256-bit AES symmetric file key & 12-byte GCM nonce
    final dataKeyBytes = enc.SecureRandom(32).bytes;
    final dataIv = enc.SecureRandom(12).bytes;
    final dataEncrypter = enc.Encrypter(enc.AES(enc.Key(dataKeyBytes), mode: enc.AESMode.gcm));
    final encryptedData = dataEncrypter.encrypt(rawJson, iv: enc.IV(dataIv));

    // 2. Wrap dataKey with userPassword using standard PBKDF2-HMAC-SHA256 (600,000 rounds) + AES-256-GCM
    final pwdSalt = enc.SecureRandom(16).bytes;
    final pwdIv = enc.SecureRandom(12).bytes;
    final derivedPwdKey = _deriveKeyPbkdf2(userPassword, pwdSalt, _pbkdf2Iterations);
    final pwdEncrypter = enc.Encrypter(enc.AES(enc.Key(derivedPwdKey), mode: enc.AESMode.gcm));
    final wrappedKeyPwd = pwdEncrypter.encryptBytes(dataKeyBytes, iv: enc.IV(pwdIv));

    final payloadMap = <String, dynamic>{
      'header': _magicHeaderV3,
      'version': 3,
      'kdf': 'PBKDF2-HMAC-SHA256',
      'iterations': _pbkdf2Iterations,
      'salt_pwd': base64Encode(pwdSalt),
      'iv_pwd': base64Encode(pwdIv),
      'wrapped_key_pwd': wrappedKeyPwd.base64,
      'iv_data': base64Encode(dataIv),
      'data': encryptedData.base64,
    };

    // 3. Wrap dataKey with recoveryKey (if provided)
    if (recoveryKey != null && recoveryKey.trim().isNotEmpty) {
      final cleanRecovery = recoveryKey.replaceAll(RegExp(r'[\s\-]'), '').toUpperCase();
      if (cleanRecovery.length >= 8) {
        final recSalt = enc.SecureRandom(16).bytes;
        final recIv = enc.SecureRandom(12).bytes;
        final derivedRecKey = _deriveKeyPbkdf2(cleanRecovery, recSalt, _pbkdf2Iterations);
        final recEncrypter = enc.Encrypter(enc.AES(enc.Key(derivedRecKey), mode: enc.AESMode.gcm));
        final wrappedKeyRec = recEncrypter.encryptBytes(dataKeyBytes, iv: enc.IV(recIv));

        payloadMap['salt_rec'] = base64Encode(recSalt);
        payloadMap['iv_rec'] = base64Encode(recIv);
        payloadMap['wrapped_key_rec'] = wrappedKeyRec.base64;
      }
    }

    return jsonEncode(payloadMap);
  }

  /// Non-blocking, native-accelerated version of [exportVaultWithPassword].
  /// Uses hardware/BoringSSL PBKDF2-HMAC-SHA256 on Android and derives the
  /// password and recovery-key wrappers in parallel.
  static Future<String> exportVaultWithPasswordAsync({
    required List<VaultItem> items,
    required String userPassword,
    String? recoveryKey,
  }) async {
    if (userPassword.length < 12) {
      throw ArgumentError('Password must be at least 12 characters long.');
    }

    final rawJson = jsonEncode({
      'version': 3,
      'exported_at': DateTime.now().toIso8601String(),
      'item_count': items.length,
      'items': items.map((e) => e.toMap()).toList(),
    });

    final dataKeyBytes = enc.SecureRandom(32).bytes;
    final dataIv = enc.SecureRandom(12).bytes;
    final dataEncrypter =
        enc.Encrypter(enc.AES(enc.Key(dataKeyBytes), mode: enc.AESMode.gcm));
    final encryptedData = dataEncrypter.encrypt(rawJson, iv: enc.IV(dataIv));

    final pwdSalt = enc.SecureRandom(16).bytes;
    final pwdIv = enc.SecureRandom(12).bytes;

    final cleanRecovery =
        recoveryKey?.replaceAll(RegExp(r'[\s\-]'), '').toUpperCase();
    final hasRecovery = cleanRecovery != null && cleanRecovery.length >= 8;
    final recSalt = hasRecovery ? enc.SecureRandom(16).bytes : null;
    final recIv = hasRecovery ? enc.SecureRandom(12).bytes : null;

    final derivations = <Future<Uint8List>>[
      NativeCryptoService.derivePbkdf2(
        password: userPassword,
        salt: pwdSalt,
        iterations: _pbkdf2Iterations,
      ),
      if (hasRecovery && recSalt != null)
        NativeCryptoService.derivePbkdf2(
          password: cleanRecovery,
          salt: recSalt,
          iterations: _pbkdf2Iterations,
        ),
    ];

    final derivedKeys = await Future.wait(derivations);
    final derivedPwdKey = derivedKeys[0];
    final pwdEncrypter =
        enc.Encrypter(enc.AES(enc.Key(derivedPwdKey), mode: enc.AESMode.gcm));
    final wrappedKeyPwd =
        pwdEncrypter.encryptBytes(dataKeyBytes, iv: enc.IV(pwdIv));

    final payloadMap = <String, dynamic>{
      'header': _magicHeaderV3,
      'version': 3,
      'kdf': 'PBKDF2-HMAC-SHA256',
      'iterations': _pbkdf2Iterations,
      'salt_pwd': base64Encode(pwdSalt),
      'iv_pwd': base64Encode(pwdIv),
      'wrapped_key_pwd': wrappedKeyPwd.base64,
      'iv_data': base64Encode(dataIv),
      'data': encryptedData.base64,
    };

    if (hasRecovery && recSalt != null && recIv != null) {
      final derivedRecKey = derivedKeys[1];
      final recEncrypter =
          enc.Encrypter(enc.AES(enc.Key(derivedRecKey), mode: enc.AESMode.gcm));
      final wrappedKeyRec =
          recEncrypter.encryptBytes(dataKeyBytes, iv: enc.IV(recIv));

      payloadMap['salt_rec'] = base64Encode(recSalt);
      payloadMap['iv_rec'] = base64Encode(recIv);
      payloadMap['wrapped_key_rec'] = wrappedKeyRec.base64;
    }

    return jsonEncode(payloadMap);
  }

  /// Non-blocking, native-accelerated version of [importVaultWithPassword].
  static Future<List<VaultItem>> importVaultWithPasswordAsync({
    required String backupPayload,
    required String userPassword,
  }) async {
    if (userPassword.isEmpty) {
      throw const FormatException('Master Password or Recovery Key required.');
    }

    try {
      final trimmed = backupPayload.trim();
      final Map<String, dynamic> payloadMap = jsonDecode(trimmed);
      final header = payloadMap['header'] as String?;

      if (header == _magicHeaderV3 || payloadMap['version'] == 3) {
        final int iterations =
            (payloadMap['iterations'] as int?) ?? _pbkdf2Iterations;
        Uint8List? dataKeyBytes;

        if (payloadMap.containsKey('wrapped_key_pwd')) {
          try {
            final pwdSalt = base64Decode(payloadMap['salt_pwd'] as String);
            final pwdIv = base64Decode(payloadMap['iv_pwd'] as String);
            final wrappedBase64 = payloadMap['wrapped_key_pwd'] as String;

            final derivedPwdKey = await NativeCryptoService.derivePbkdf2(
              password: userPassword,
              salt: pwdSalt,
              iterations: iterations,
            );
            final pwdEncrypter = enc.Encrypter(
                enc.AES(enc.Key(derivedPwdKey), mode: enc.AESMode.gcm));
            final unwrapped = pwdEncrypter.decryptBytes(
              enc.Encrypted.fromBase64(wrappedBase64),
              iv: enc.IV(pwdIv),
            );
            if (unwrapped.length == 32) {
              dataKeyBytes = Uint8List.fromList(unwrapped);
            }
          } catch (_) {}
        }

        if (dataKeyBytes == null && payloadMap.containsKey('wrapped_key_rec')) {
          try {
            final cleanKey =
                userPassword.replaceAll(RegExp(r'[\s\-]'), '').toUpperCase();
            final recSalt = base64Decode(payloadMap['salt_rec'] as String);
            final recIv = base64Decode(payloadMap['iv_rec'] as String);
            final wrappedRecBase64 = payloadMap['wrapped_key_rec'] as String;

            final derivedRecKey = await NativeCryptoService.derivePbkdf2(
              password: cleanKey,
              salt: recSalt,
              iterations: iterations,
            );
            final recEncrypter = enc.Encrypter(
                enc.AES(enc.Key(derivedRecKey), mode: enc.AESMode.gcm));
            final unwrapped = recEncrypter.decryptBytes(
              enc.Encrypted.fromBase64(wrappedRecBase64),
              iv: enc.IV(recIv),
            );
            if (unwrapped.length == 32) {
              dataKeyBytes = Uint8List.fromList(unwrapped);
            }
          } catch (_) {}
        }

        if (dataKeyBytes == null) {
          throw const FormatException(
              'Incorrect Master Password or Recovery Key. Please check your credentials and try again.');
        }

        final dataIv = base64Decode(payloadMap['iv_data'] as String);
        final encryptedDataBase64 = payloadMap['data'] as String;
        final dataEncrypter = enc.Encrypter(
            enc.AES(enc.Key(dataKeyBytes), mode: enc.AESMode.gcm));
        final decryptedJson =
            dataEncrypter.decrypt64(encryptedDataBase64, iv: enc.IV(dataIv));
        final Map<String, dynamic> data = jsonDecode(decryptedJson);

        final List itemsRaw = data['items'] as List;
        return itemsRaw
            .map((e) => VaultItem.fromMap(e as Map<String, dynamic>))
            .toList();
      }
    } catch (e) {
      if (e is FormatException) rethrow;
    }

    return Isolate.run(() => importVaultWithPassword(
          backupPayload: backupPayload,
          userPassword: userPassword,
        ));
  }

  /// Restores [VaultItem] list from a backup payload.
  /// Can decrypt using [userPassword] (Master Password OR Recovery Key).
  static List<VaultItem> importVaultWithPassword({
    required String backupPayload,
    required String userPassword,
  }) {
    if (userPassword.isEmpty) {
      throw const FormatException('Master Password or Recovery Key required.');
    }

    try {
      final trimmed = backupPayload.trim();
      final Map<String, dynamic> payloadMap = jsonDecode(trimmed);
      final header = payloadMap['header'] as String?;

      // ── V3 Envelope Backup (Standard PBKDF2-HMAC-SHA256 600k + AES-256-GCM) ──
      if (header == _magicHeaderV3 || payloadMap['version'] == 3) {
        final int iterations = (payloadMap['iterations'] as int?) ?? _pbkdf2Iterations;
        Uint8List? dataKeyBytes;

        if (payloadMap.containsKey('wrapped_key_pwd')) {
          try {
            final pwdSalt = base64Decode(payloadMap['salt_pwd'] as String);
            final pwdIv = base64Decode(payloadMap['iv_pwd'] as String);
            final wrappedBase64 = payloadMap['wrapped_key_pwd'] as String;

            final derivedPwdKey = _deriveKeyPbkdf2(userPassword, pwdSalt, iterations);
            final pwdEncrypter = enc.Encrypter(enc.AES(enc.Key(derivedPwdKey), mode: enc.AESMode.gcm));
            final unwrapped = pwdEncrypter.decryptBytes(enc.Encrypted.fromBase64(wrappedBase64), iv: enc.IV(pwdIv));
            if (unwrapped.length == 32) {
              dataKeyBytes = Uint8List.fromList(unwrapped);
            }
          } catch (_) {}
        }

        if (dataKeyBytes == null && payloadMap.containsKey('wrapped_key_rec')) {
          try {
            final cleanKey = userPassword.replaceAll(RegExp(r'[\s\-]'), '').toUpperCase();
            final recSalt = base64Decode(payloadMap['salt_rec'] as String);
            final recIv = base64Decode(payloadMap['iv_rec'] as String);
            final wrappedRecBase64 = payloadMap['wrapped_key_rec'] as String;

            final derivedRecKey = _deriveKeyPbkdf2(cleanKey, recSalt, iterations);
            final recEncrypter = enc.Encrypter(enc.AES(enc.Key(derivedRecKey), mode: enc.AESMode.gcm));
            final unwrapped = recEncrypter.decryptBytes(enc.Encrypted.fromBase64(wrappedRecBase64), iv: enc.IV(recIv));
            if (unwrapped.length == 32) {
              dataKeyBytes = Uint8List.fromList(unwrapped);
            }
          } catch (_) {}
        }

        if (dataKeyBytes == null) {
          throw const FormatException('Incorrect Master Password or Recovery Key. Please check your credentials and try again.');
        }

        final dataIv = base64Decode(payloadMap['iv_data'] as String);
        final encryptedDataBase64 = payloadMap['data'] as String;
        final dataEncrypter = enc.Encrypter(enc.AES(enc.Key(dataKeyBytes), mode: enc.AESMode.gcm));
        final decryptedJson = dataEncrypter.decrypt64(encryptedDataBase64, iv: enc.IV(dataIv));
        final Map<String, dynamic> data = jsonDecode(decryptedJson);

        final List itemsRaw = data['items'] as List;
        return itemsRaw.map((e) => VaultItem.fromMap(e as Map<String, dynamic>)).toList();
      }

      // ── V2 Envelope Backup (Dual Password + Recovery Key Support) ──
      if (header == _magicHeaderV2 || payloadMap['version'] == 2) {
        Uint8List? dataKeyBytes;

        // A. Try unwrapping with userPassword (Master Password)
        if (payloadMap.containsKey('wrapped_key_pwd')) {
          try {
            final pwdSalt = base64Decode(payloadMap['salt_pwd'] as String);
            final pwdIv = base64Decode(payloadMap['iv_pwd'] as String);
            final wrappedBase64 = payloadMap['wrapped_key_pwd'] as String;

            final derivedPwdKey = _deriveKey(userPassword, pwdSalt);
            final pwdEncrypter = enc.Encrypter(enc.AES(enc.Key(derivedPwdKey), mode: enc.AESMode.cbc));
            final unwrapped = pwdEncrypter.decryptBytes(enc.Encrypted.fromBase64(wrappedBase64), iv: enc.IV(pwdIv));
            if (unwrapped.length == 32) {
              dataKeyBytes = Uint8List.fromList(unwrapped);
            }
          } catch (_) {}
        }

        // B. If password failed, try normalized recovery key
        if (dataKeyBytes == null && payloadMap.containsKey('wrapped_key_rec')) {
          try {
            final cleanKey = userPassword.replaceAll(RegExp(r'[\s\-]'), '').toUpperCase();
            final recSalt = base64Decode(payloadMap['salt_rec'] as String);
            final recIv = base64Decode(payloadMap['iv_rec'] as String);
            final wrappedRecBase64 = payloadMap['wrapped_key_rec'] as String;

            final derivedRecKey = _deriveKey(cleanKey, recSalt);
            final recEncrypter = enc.Encrypter(enc.AES(enc.Key(derivedRecKey), mode: enc.AESMode.cbc));
            final unwrapped = recEncrypter.decryptBytes(enc.Encrypted.fromBase64(wrappedRecBase64), iv: enc.IV(recIv));
            if (unwrapped.length == 32) {
              dataKeyBytes = Uint8List.fromList(unwrapped);
            }
          } catch (_) {}
        }

        if (dataKeyBytes == null) {
          throw const FormatException('Incorrect Master Password or Recovery Key. Please check your credentials and try again.');
        }

        // C. Decrypt the actual data payload with the recovered 256-bit symmetric key
        final dataIv = base64Decode(payloadMap['iv_data'] as String);
        final encryptedDataBase64 = payloadMap['data'] as String;
        final dataEncrypter = enc.Encrypter(enc.AES(enc.Key(dataKeyBytes), mode: enc.AESMode.cbc));
        final decryptedJson = dataEncrypter.decrypt64(encryptedDataBase64, iv: enc.IV(dataIv));
        final Map<String, dynamic> data = jsonDecode(decryptedJson);

        final List itemsRaw = data['items'] as List;
        return itemsRaw.map((e) => VaultItem.fromMap(e as Map<String, dynamic>)).toList();
      }

      // ── V1 Direct PBKDF2 Backup ──
      if (header == _magicHeaderV1 || header == _legacyMagicHeader || payloadMap.containsKey('salt')) {
        if (userPassword.isEmpty) {
          throw const FormatException('Master Password required for this backup.');
        }
        final salt = base64Decode(payloadMap['salt'] as String);
        final iv = base64Decode(payloadMap['iv'] as String);
        final encryptedBase64 = payloadMap['data'] as String;

        try {
          final derivedKeyBytes = _deriveKey(userPassword, salt);
          final key = enc.Key(derivedKeyBytes);
          final encrypter = enc.Encrypter(enc.AES(key, mode: enc.AESMode.cbc));

          final decryptedJson = encrypter.decrypt64(encryptedBase64, iv: enc.IV(iv));
          final Map<String, dynamic> data = jsonDecode(decryptedJson);

          final List itemsRaw = data['items'] as List;
          return itemsRaw.map((e) => VaultItem.fromMap(e as Map<String, dynamic>)).toList();
        } catch (_) {
          final cleanKey = userPassword.replaceAll(RegExp(r'[\s\-]'), '').toUpperCase();
          final derivedKeyBytes = _deriveKey(cleanKey, salt);
          final key = enc.Key(derivedKeyBytes);
          final encrypter = enc.Encrypter(enc.AES(key, mode: enc.AESMode.cbc));

          final decryptedJson = encrypter.decrypt64(encryptedBase64, iv: enc.IV(iv));
          final Map<String, dynamic> data = jsonDecode(decryptedJson);

          final List itemsRaw = data['items'] as List;
          return itemsRaw.map((e) => VaultItem.fromMap(e as Map<String, dynamic>)).toList();
        }
      }

      throw const FormatException('Invalid backup format or incompatible file.');
    } on ArgumentError catch (e) {
      if (e.message.toString().toLowerCase().contains('pad block') ||
          e.toString().toLowerCase().contains('pad block') ||
          e.toString().toLowerCase().contains('padding')) {
        throw const FormatException('Incorrect Master Password or Recovery Key. Please check your credentials and try again.');
      }
      throw const FormatException('Incorrect credentials or corrupted backup file.');
    } catch (e) {
      if (e is FormatException) rethrow;
      throw const FormatException('Incorrect Master Password or Recovery Key.');
    }
  }

  static Uint8List _deriveKeyPbkdf2(String password, Uint8List salt, int iterations) {
    return NativeCryptoService.derivePbkdf2PureDart(password, salt, iterations);
  }

  /// Legacy V1/V2 key derivation kept solely for backward-compatible backup imports.
  static Uint8List _deriveKey(String password, Uint8List salt) {
    // 10,000 iterations of HMAC-SHA256 PBKDF2
    var hash = Hmac(sha256, utf8.encode(password)).convert(salt).bytes;
    for (int i = 0; i < 9999; i++) {
      hash = Hmac(sha256, utf8.encode(password)).convert(hash).bytes;
    }
    return Uint8List.fromList(hash);
  }
}
