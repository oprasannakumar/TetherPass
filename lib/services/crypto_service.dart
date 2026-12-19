import 'dart:math';
import 'dart:typed_data';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:pointycastle/export.dart' as pc;

/// Handles AES-256 encryption and decryption.
///
/// The 32-byte key is generated once and persisted in [FlutterSecureStorage]
/// which is backed by the Android Keystore on Android. This ensures the key
/// never leaves secure hardware.
class CryptoService {
  static const _keyAlias = 'card_vault_aes_key';
  static const _ivAlias = 'card_vault_aes_iv';

  final FlutterSecureStorage _storage = const FlutterSecureStorage(
    aOptions: AndroidOptions(
      encryptedSharedPreferences: true,
    ),
  );

  static const _gcmPrefix = 'gcm:';

  late enc.Encrypter _gcmEncrypter;
  late enc.Encrypter _legacyCbcEncrypter;
  late enc.IV _legacyIv;

  bool _initialised = false;

  /// Must be called once before any encrypt/decrypt operations.
  Future<void> init() async {
    if (_initialised) return;

    // Retrieve or generate the 32-byte AES key.
    String? keyB64 = await _storage.read(key: _keyAlias);
    if (keyB64 == null) {
      final keyBytes = _generateRandomBytes(32);
      keyB64 = enc.Key(keyBytes).base64;
      await _storage.write(key: _keyAlias, value: keyB64);
    }

    // Legacy static IV kept only for backward-compatible decryption of older records.
    String? ivB64 = await _storage.read(key: _ivAlias);
    if (ivB64 == null) {
      final ivBytes = _generateRandomBytes(16);
      ivB64 = enc.IV(ivBytes).base64;
      await _storage.write(key: _ivAlias, value: ivB64);
    }

    final key = enc.Key.fromBase64(keyB64);
    _legacyIv = enc.IV.fromBase64(ivB64);
    _gcmEncrypter = enc.Encrypter(enc.AES(key, mode: enc.AESMode.gcm));
    _legacyCbcEncrypter = enc.Encrypter(enc.AES(key, mode: enc.AESMode.cbc));
    _initialised = true;
  }

  /// Encrypts [plaintext] using AES-256-GCM with a fresh random 12-byte IV per record.
  String encrypt(String plaintext) {
    _assertInit();
    final iv = enc.IV(_generateRandomBytes(12));
    final encrypted = _gcmEncrypter.encrypt(plaintext, iv: iv);
    return '$_gcmPrefix${iv.base64}:${encrypted.base64}';
  }

  /// Decrypts [ciphertext] (supports both per-record AES-256-GCM and legacy AES-256-CBC).
  String decrypt(String ciphertext) {
    _assertInit();
    try {
      if (ciphertext.startsWith(_gcmPrefix)) {
        final parts = ciphertext.substring(_gcmPrefix.length).split(':');
        if (parts.length != 2) {
          throw const FormatException('Decryption failed: Malformed GCM payload.');
        }
        final iv = enc.IV.fromBase64(parts[0]);
        final encrypted = enc.Encrypted.fromBase64(parts[1]);
        return _gcmEncrypter.decrypt(encrypted, iv: iv);
      }

      final encrypted = enc.Encrypted.fromBase64(ciphertext);
      return _legacyCbcEncrypter.decrypt(encrypted, iv: _legacyIv);
    } on pc.InvalidCipherTextException {
      throw const FormatException('Decryption failed: Device key mismatch or invalid data block.');
    } on ArgumentError catch (e) {
      if (e.message.toString().toLowerCase().contains('pad block') ||
          e.toString().toLowerCase().contains('pad block') ||
          e.toString().toLowerCase().contains('padding') ||
          e.toString().toLowerCase().contains('mac')) {
        throw const FormatException('Decryption failed: Device key mismatch or invalid data block.');
      }
      rethrow;
    }
  }

  void _assertInit() {
    if (!_initialised) {
      throw StateError('CryptoService.init() must be called before use.');
    }
  }

  static Uint8List _generateRandomBytes(int length) {
    final random = Random.secure();
    return Uint8List.fromList(
      List<int>.generate(length, (_) => random.nextInt(256)),
    );
  }
}
