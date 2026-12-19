import 'dart:convert';
import 'dart:isolate';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pointycastle/export.dart' as pc;

/// Hardware/native-accelerated cryptographic helpers with pure-Dart isolate fallback.
///
/// On Android, [derivePbkdf2] delegates PBKDF2-HMAC-SHA256 to `SecretKeyFactory`
/// (`PBKDF2WithHmacSHA256` backed by BoringSSL/Conscrypt in native C/ARM64 code),
/// reducing 600,000-iteration derivation from ~5-10 seconds in pure Dart to <100ms
/// without blocking the UI thread.
class NativeCryptoService {
  NativeCryptoService._();

  static const MethodChannel _channel =
      MethodChannel('com.oprasannakumar.tetherpass/crypto');

  /// Derives a [keyLengthBytes] key using PBKDF2-HMAC-SHA256 asynchronously.
  static Future<Uint8List> derivePbkdf2({
    required String password,
    required Uint8List salt,
    required int iterations,
    int keyLengthBytes = 32,
  }) async {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        final result = await _channel.invokeMethod<Uint8List>('derivePbkdf2', {
          'password': password,
          'salt': salt,
          'iterations': iterations,
          'keyLengthBits': keyLengthBytes * 8,
        });
        if (result != null && result.length == keyLengthBytes) {
          return result;
        }
      } on MissingPluginException {
        // Running in unit test or without engine; fall through to Isolate fallback.
      } on PlatformException {
        // Algorithm unavailable on older API or unexpected error; fall through.
      } catch (_) {
        // Safe fallback if binding is not initialized in pure-Dart tests.
      }
    }

    return Isolate.run(
      () => derivePbkdf2PureDart(
        password,
        salt,
        iterations,
        keyLengthBytes: keyLengthBytes,
      ),
    );
  }

  /// Pure-Dart PointyCastle PBKDF2-HMAC-SHA256 fallback.
  static Uint8List derivePbkdf2PureDart(
    String password,
    Uint8List salt,
    int iterations, {
    int keyLengthBytes = 32,
  }) {
    final derivator = pc.PBKDF2KeyDerivator(pc.HMac(pc.SHA256Digest(), 64))
      ..init(pc.Pbkdf2Parameters(salt, iterations, keyLengthBytes));
    return derivator.process(Uint8List.fromList(utf8.encode(password)));
  }
}
