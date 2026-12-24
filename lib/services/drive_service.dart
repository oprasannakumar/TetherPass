import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;

import 'crypto_service.dart';
import 'database_service.dart';
import 'secure_backup_export_service.dart';
import 'vault_security_service.dart';
import 'device_identity_service.dart';

export 'secure_backup_export_service.dart' show MasterPasswordRequiredException;

/// Handles Google Drive App Data backup and restore.
class DriveService extends ChangeNotifier {
  static const _backupFileName = 'card_vault_backup_v2.json';
  static const _previousBackupFileName = 'card_vault_backup_previous.json';
  static const _scopes = ['https://www.googleapis.com/auth/drive.appdata'];

  final CryptoService cryptoService;
  final DatabaseService databaseService;
  final VaultSecurityService? vaultSecurityService;

  DriveService({
    required this.cryptoService,
    required this.databaseService,
    this.vaultSecurityService,
  }) {
    // Listen to Google Sign-In state changes in real time
    _googleSignIn.onCurrentUserChanged.listen((account) {
      _currentUser = account;
      notifyListeners();
    });

    // Automatically restore signed-in Google account silently on app launch
    trySilentSignIn();
  }

  final GoogleSignIn _googleSignIn = GoogleSignIn(scopes: _scopes);

  GoogleSignInAccount? _currentUser;
  bool get isSignedIn => _currentUser != null;
  GoogleSignInAccount? get currentUser => _currentUser;
  String? get userEmail => _currentUser?.email;
  String? get userDisplayName => _currentUser?.displayName;
  String? get userPhotoUrl => _currentUser?.photoUrl;
  String? lastError;

  // ─── Auth ─────────────────────────────────────────────────────────────────

  Future<bool> signIn() async {
    lastError = null;
    try {
      _currentUser = await _googleSignIn.signIn();
      notifyListeners();
      return _currentUser != null;
    } catch (e) {
      lastError = e.toString();
      notifyListeners();
      return false;
    }
  }

  Future<void> signOut() async {
    try {
      await _googleSignIn.signOut();
    } catch (_) {}
    _currentUser = null;
    notifyListeners();
  }

  /// Permanently deletes ALL TetherPass cloud backups, device registrations,
  /// and browser-extension session/request files from the user's Google Drive
  /// appDataFolder, then revokes & disconnects Google Sign-In.
  Future<int> deleteAllCloudData() async {
    final api = await _getDriveApi();
    int deletedCount = 0;
    String? pageToken;

    do {
      final fileList = await api.files.list(
        spaces: 'appDataFolder',
        $fields: 'nextPageToken, files(id, name)',
        pageToken: pageToken,
      );
      final files = fileList.files ?? [];
      for (final file in files) {
        final id = file.id;
        if (id != null && id.isNotEmpty) {
          await api.files.delete(id);
          deletedCount++;
        }
      }
      pageToken = fileList.nextPageToken;
    } while (pageToken != null && pageToken.isNotEmpty);

    try {
      await _googleSignIn.disconnect();
    } catch (_) {
      try {
        await _googleSignIn.signOut();
      } catch (_) {}
    }
    _currentUser = null;
    notifyListeners();
    return deletedCount;
  }

  /// Attempts silent sign-in using cached credentials.
  Future<bool> trySilentSignIn() async {
    try {
      _currentUser = await _googleSignIn.signInSilently();
      if (_currentUser != null) {
        notifyListeners();
      }
      return _currentUser != null;
    } catch (_) {
      return false;
    }
  }

  // ─── Drive API Client ─────────────────────────────────────────────────────

  Future<drive.DriveApi> _getDriveApi() async {
    final account = _currentUser;
    if (account == null) throw Exception('Not signed in to Google.');
    final authHeaders = await account.authHeaders;
    final client = _GoogleAuthClient(authHeaders);
    return drive.DriveApi(client);
  }

  // ─── Backup ───────────────────────────────────────────────────────────────

  /// Checks if a valid cloud backup already exists on Google Drive.
  Future<bool> hasExistingBackup() async {
    try {
      final api = await _getDriveApi();
      final id = await _findBackupFile(api);
      if (id != null) return true;
      final prevId = await _findNamedFile(api, _previousBackupFileName);
      return prevId != null;
    } catch (_) {
      return false;
    }
  }

  Future<void> backup({bool forceEmpty = false, String? masterPassword}) async {
    // DURESS SAFEGUARD: Never overwrite or sync cloud backup when in Decoy Vault mode!
    if (databaseService.isDecoyMode) {
      throw Exception('BLOCKED_DECOY_MODE: Cloud backup is disabled in Decoy Vault mode.');
    }

    final api = await _getDriveApi();
    final items = await databaseService.getAllItems();
    final existing = await _findBackupFile(api);

    // ANTI-DATA-LOSS SAFEGUARD:
    // If local database is empty and a cloud backup already exists on Google Drive,
    // refuse to silently overwrite unless explicitly confirmed by user.
    if (items.isEmpty && existing != null && !forceEmpty) {
      throw Exception('BLOCKED_EMPTY_BACKUP: Cannot overwrite existing cloud backup with 0 items. Please restore your vault instead.');
    }

    // CLOUD REVISION SNAPSHOT:
    // Before overwriting the main backup file, preserve the existing backup as a fallback snapshot!
    if (existing != null) {
      try {
        final previousContent = await _downloadDirectFileContent(api, existing);
        if (previousContent.isNotEmpty && !previousContent.contains('"item_count":0')) {
          await uploadTextFile(_previousBackupFileName, previousContent);
        }
      } catch (_) {}
    }

    // Always encrypt cloud backups with Master Password so they can be restored across devices/reinstalls
    final masterPwd = (masterPassword != null && masterPassword.isNotEmpty)
        ? masterPassword
        : await vaultSecurityService?.getMasterPassword();
    final recoveryKey = await vaultSecurityService?.getRecoveryKey();
    if (masterPwd == null || masterPwd.isEmpty) {
      throw const MasterPasswordRequiredException('');
    }
    final encryptedData = await SecureBackupExportService.exportVaultWithPasswordAsync(
      items: items,
      userPassword: masterPwd,
      recoveryKey: recoveryKey,
    );

    final bytes = utf8.encode(encryptedData);
    final stream = Stream.value(bytes);

    final fileMetadata = drive.File()
      ..name = _backupFileName
      ..parents = existing == null ? ['appDataFolder'] : null;

    final media = drive.Media(stream, bytes.length, contentType: 'text/plain');

    if (existing == null) {
      await api.files.create(fileMetadata, uploadMedia: media);
    } else {
      await api.files.update(
        fileMetadata,
        existing,
        uploadMedia: media,
      );
    }
  }

  Future<String> _downloadDirectFileContent(drive.DriveApi api, String fileId) async {
    final response = await api.files.get(
      fileId,
      downloadOptions: drive.DownloadOptions.fullMedia,
    ) as drive.Media;

    final chunks = <int>[];
    await for (final chunk in response.stream) {
      chunks.addAll(chunk);
    }
    return utf8.decode(chunks).trim();
  }

  // ─── Restore ──────────────────────────────────────────────────────────────

  /// Downloads raw backup payload string from Google Drive without decrypting.
  /// Automatically falls back to previous backup snapshot if main backup is empty or corrupted.
  Future<String> downloadRawBackupPayload() async {
    final api = await _getDriveApi();
    var fileId = await _findBackupFile(api);

    if (fileId == null) {
      // Check if previous backup snapshot exists
      fileId = await _findNamedFile(api, _previousBackupFileName);
    }

    if (fileId == null) throw Exception('No backup file found in Google Drive.');

    var content = await _downloadDirectFileContent(api, fileId);

    // If main backup was mistakenly overwritten with 0 items, check if previous snapshot has real data!
    if (content.contains('"item_count":0')) {
      final prevId = await _findNamedFile(api, _previousBackupFileName);
      if (prevId != null && prevId != fileId) {
        try {
          final prevContent = await _downloadDirectFileContent(api, prevId);
          if (prevContent.isNotEmpty && !prevContent.contains('"item_count":0')) {
            return prevContent;
          }
        } catch (_) {}
      }
    }

    return content;
  }

  Future<int> restore({
    String? masterPassword,
    String? rawPayload,
  }) async {
    final encryptedPayload = rawPayload ?? await downloadRawBackupPayload();

    // 1. If encrypted with Master Password via SecureBackupExportService
    final isMasterPasswordEncrypted = encryptedPayload.startsWith('{') &&
        (encryptedPayload.contains('TETHERPASS_SECURE_BACKUP') ||
         encryptedPayload.contains('CARDVAULT_SECURE_BACKUP'));

    if (isMasterPasswordEncrypted) {
      final pwd = masterPassword ?? await vaultSecurityService?.getMasterPassword();

      if (pwd == null || pwd.isEmpty) {
        throw MasterPasswordRequiredException(encryptedPayload);
      }
      try {
        final items = await SecureBackupExportService.importVaultWithPasswordAsync(
          backupPayload: encryptedPayload,
          userPassword: pwd,
        );
        await databaseService.insertItemsBatch(items);
        return items.length;
      } catch (e) {
        // If decryption failed, prompt user to enter their password
        throw MasterPasswordRequiredException(encryptedPayload);
      }
    }

    // 2. Legacy device-hardware-encrypted payload
    try {
      return await databaseService.importEncryptedBackup(encryptedPayload, masterPassword: masterPassword);
    } on MasterPasswordRequiredException {
      rethrow;
    } catch (e) {
      final errLower = e.toString().toLowerCase();
      final isKeyMismatch = errLower.contains('pad block') ||
          errLower.contains('master password') ||
          errLower.contains('device key mismatch') ||
          errLower.contains('decryption failed') ||
          errLower.contains('invalidciphertext');

      // If primary cloud file was encrypted with a previous device-only key,
      // try falling back to the previous cloud snapshot if one exists.
      if (isKeyMismatch && rawPayload == null) {
        try {
          final prevPayload = await downloadTextFile(_previousBackupFileName);
          if (prevPayload != null &&
              prevPayload.trim().isNotEmpty &&
              prevPayload.trim() != encryptedPayload.trim()) {
            return await restore(masterPassword: masterPassword, rawPayload: prevPayload);
          }
        } on MasterPasswordRequiredException {
          rethrow;
        } catch (_) {}
      }

      if (isKeyMismatch) {
        throw const FormatException(
          'This cloud backup was encrypted with a previous device key and cannot be decrypted after a package/device change. Please export a password-protected backup from the previous app or create a fresh backup.',
        );
      }
      rethrow;
    }
  }

  // ─── Custom Text File Management (for Browser Extension Auth) ─────────────

  Future<void> uploadTextFile(String fileName, String content) async {
    final api = await _getDriveApi();
    final bytes = utf8.encode(content);
    final stream = Stream.value(bytes);
    final existing = await _findNamedFile(api, fileName);

    final fileMetadata = drive.File()
      ..name = fileName
      ..parents = existing == null ? ['appDataFolder'] : null;

    final media = drive.Media(stream, bytes.length, contentType: 'application/json');

    if (existing == null) {
      await api.files.create(fileMetadata, uploadMedia: media);
    } else {
      await api.files.update(fileMetadata, existing, uploadMedia: media);
    }
  }

  Future<String?> downloadTextFile(String fileName) async {
    try {
      final api = await _getDriveApi();
      final fileId = await _findNamedFile(api, fileName);
      if (fileId == null) return null;

      final res = await api.files.get(
        fileId,
        downloadOptions: drive.DownloadOptions.fullMedia,
      ) as drive.Media;

      final bytes = <int>[];
      await for (final chunk in res.stream) {
        bytes.addAll(chunk);
      }
      return utf8.decode(bytes);
    } catch (_) {
      return null;
    }
  }

  // ─── Desktop Access Request & Mobile Pop-up Handshake ─────────────────────

  static const accessRequestFileName = 'card_vault_access_request.json';
  static const devicesFileName = 'card_vault_devices.json';
  static const activeSessionsFileName = 'card_vault_active_sessions.json';

  /// Registers this mobile device in Google Drive so Windows Extension can detect multiple devices.
  /// Automatically clears any stale removal mark for this device, establishes fresh session time, and deduplicates.
  Future<void> registerDeviceOnDrive() async {
    if (!isSignedIn) return;
    try {
      final myId = await DeviceIdentityService.getDeviceId();
      final myName = await DeviceIdentityService.getDeviceName();
      final now = DateTime.now().millisecondsSinceEpoch;

      await DeviceIdentityService.updateSessionRegistrationTime(now);

      List<dynamic> deviceList = [];
      List<dynamic> removedList = [];
      final existingText = await downloadTextFile(devicesFileName);
      if (existingText != null && existingText.trim().isNotEmpty) {
        try {
          final data = jsonDecode(existingText) as Map<String, dynamic>;
          deviceList = (data['devices'] as List<dynamic>?) ?? [];
          removedList = (data['removedDevices'] as List<dynamic>?) ?? [];
        } catch (_) {}
      }

      // User logged into this device: clear any old removal mark so device is not blocked
      removedList.removeWhere((r) => r is Map && r['deviceId'] == myId);

      // Deduplicate: remove any stale device entry with matching deviceId or identical name
      deviceList.removeWhere((d) {
        if (d is! Map) return true;
        if (d['deviceId'] == myId) return true;
        if (d['deviceName'] == myName && d['deviceId'] != myId) {
          return true; // Stale duplicate entry from previous install
        }
        return false;
      });

      deviceList.add({
        'deviceId': myId,
        'deviceName': myName,
        'platform': Platform.isAndroid ? 'Android' : (Platform.isIOS ? 'iOS' : 'Mobile'),
        'lastActive': now,
      });

      final payload = jsonEncode({
        'devices': deviceList,
        'removedDevices': removedList,
      });
      await uploadTextFile(devicesFileName, payload);
    } catch (_) {}
  }

  /// Checks if this mobile phone was remotely removed AFTER this phone's current active session began.
  Future<bool> isCurrentDeviceRemoved() async {
    if (!isSignedIn) return false;
    try {
      final myId = await DeviceIdentityService.getDeviceId();
      final regTime = await DeviceIdentityService.getSessionRegistrationTime();
      final existingText = await downloadTextFile(devicesFileName);
      if (existingText == null || existingText.trim().isEmpty) return false;

      final data = jsonDecode(existingText) as Map<String, dynamic>;
      final removedList = (data['removedDevices'] as List<dynamic>?) ?? [];
      
      // Only trigger if removed timestamp is strictly newer than when this device logged in
      return removedList.any((r) {
        if (r is! Map || r['deviceId'] != myId) return false;
        final removedAt = (r['removedAt'] as num?)?.toInt() ?? 0;
        return removedAt > regTime;
      });
    } catch (_) {
      return false;
    }
  }

  /// Consumes and clears the remote wipe command from Google Drive after wipe is executed
  Future<void> acknowledgeAndClearDeviceWipe() async {
    if (!isSignedIn) return;
    try {
      final myId = await DeviceIdentityService.getDeviceId();
      final existingText = await downloadTextFile(devicesFileName);
      if (existingText == null || existingText.trim().isEmpty) return;

      final data = jsonDecode(existingText) as Map<String, dynamic>;
      final deviceList = (data['devices'] as List<dynamic>?) ?? [];
      final removedList = (data['removedDevices'] as List<dynamic>?) ?? [];

      removedList.removeWhere((r) => r is Map && r['deviceId'] == myId);

      final payload = jsonEncode({
        'devices': deviceList,
        'removedDevices': removedList,
      });
      await uploadTextFile(devicesFileName, payload);
    } catch (_) {}
  }

  /// Fetches the list of all registered mobile devices from Google Drive.
  Future<List<Map<String, dynamic>>> getRegisteredDevices() async {
    if (!isSignedIn) return [];
    try {
      final text = await downloadTextFile(devicesFileName);
      if (text == null || text.trim().isEmpty) return [];
      final data = jsonDecode(text) as Map<String, dynamic>;
      final list = (data['devices'] as List<dynamic>?) ?? [];
      return list.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {
      return [];
    }
  }

  /// Removes a registered device from Google Drive by its deviceId and logs it in removedDevices for remote wipe.
  Future<bool> removeRegisteredDevice(String deviceId) async {
    if (!isSignedIn) return false;
    try {
      final text = await downloadTextFile(devicesFileName);
      List<dynamic> deviceList = [];
      List<dynamic> removedList = [];
      if (text != null && text.trim().isNotEmpty) {
        try {
          final data = jsonDecode(text) as Map<String, dynamic>;
          deviceList = (data['devices'] as List<dynamic>?) ?? [];
          removedList = (data['removedDevices'] as List<dynamic>?) ?? [];
        } catch (_) {}
      }

      final updatedDevices = deviceList.where((d) => (d is Map && d['deviceId'] != deviceId)).toList();
      removedList.removeWhere((r) => r is Map && r['deviceId'] == deviceId);
      removedList.add({
        'deviceId': deviceId,
        'removedAt': DateTime.now().millisecondsSinceEpoch,
      });

      final payload = jsonEncode({
        'devices': updatedDevices,
        'removedDevices': removedList,
      });
      await uploadTextFile(devicesFileName, payload);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Renames a registered device in Google Drive.
  Future<bool> renameRegisteredDevice(String deviceId, String newName) async {
    if (!isSignedIn) return false;
    try {
      final list = await getRegisteredDevices();
      for (final d in list) {
        if (d['deviceId'] == deviceId) {
          d['deviceName'] = newName.trim();
        }
      }
      final payload = jsonEncode({'devices': list});
      await uploadTextFile(devicesFileName, payload);

      // If it's this device, also update local storage
      final myId = await DeviceIdentityService.getDeviceId();
      if (deviceId == myId) {
        await DeviceIdentityService.setDeviceName(newName);
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Checks Google Drive for pending desktop extension access requests.
  /// Ignores requests targeted specifically at other mobile devices.
  Future<Map<String, dynamic>?> checkForPendingAccessRequest() async {
    if (!isSignedIn) return null;
    try {
      final text = await downloadTextFile(accessRequestFileName);
      if (text == null || text.trim().isEmpty) return null;
      final data = jsonDecode(text) as Map<String, dynamic>;
      final status = data['status'] as String?;
      final expiresAt = data['expiresAt'] as int?;
      final now = DateTime.now().millisecondsSinceEpoch;

      if (status == 'PENDING' && (expiresAt == null || now < expiresAt)) {
        // QR scan requests must NOT pop up unsolicited approval dialogs on the phone!
        // They are strictly approved when the user explicitly scans the QR code in BrowserExtensionScreen.
        final authMode = (data['authMode'] ?? data['mode'] ?? '').toString().toUpperCase();
        if (authMode == 'QR') {
          return null;
        }

        // Multi-device targeting check:
        final targetDeviceId = data['targetDeviceId'] as String?;
        final myId = await DeviceIdentityService.getDeviceId();

        if (targetDeviceId != null &&
            targetDeviceId != 'ALL' &&
            targetDeviceId.isNotEmpty &&
            targetDeviceId != myId) {
          // Request is specifically intended for another mobile device
          return null;
        }

        return data;
      }
    } catch (_) {}
    return null;
  }

  /// Checks status and full details of a specific access request
  Future<Map<String, dynamic>?> getAccessRequestDetails(String requestId) async {
    if (!isSignedIn) return null;
    try {
      final text = await downloadTextFile(accessRequestFileName);
      if (text == null || text.trim().isEmpty) return null;
      final data = jsonDecode(text) as Map<String, dynamic>;
      if (data['requestId'] == requestId) {
        return data;
      }
    } catch (_) {}
    return null;
  }

  /// Checks status of a specific access request (useful for multi-device sync)
  Future<String?> getAccessRequestStatus(String requestId) async {
    final details = await getAccessRequestDetails(requestId);
    return details?['status'] as String?;
  }

  /// Responds to the pending desktop extension access request.
  /// Handles multi-mobile synchronization gracefully without conflicts.
  Future<bool> respondToAccessRequest({
    required String requestId,
    required bool approved,
    String? deviceName,
    String? masterPassword,
  }) async {
    if (!isSignedIn) return false;
    try {
      // Validate that the request on Drive is still PENDING and NOT expired
      final reqDetails = await getAccessRequestDetails(requestId);
      if (reqDetails == null) return false;
      final currentStatus = reqDetails['status'] as String?;
      final reqExpiresAt = (reqDetails['expiresAt'] as num?)?.toInt();
      final nowMs = DateTime.now().millisecondsSinceEpoch;

      if (currentStatus == 'EXPIRED' ||
          (reqExpiresAt != null && nowMs > reqExpiresAt && currentStatus != 'APPROVED')) {
        return false; // Code expired on desktop! Refuse to approve or create zombie session
      }
      if (currentStatus != null && currentStatus != 'PENDING') {
        return true; // Already processed by another linked mobile device
      }

      // Ensure the cloud backup is up-to-date and encrypted with the current
      // Master Password + Recovery Key BEFORE stamping sessionStartTime and
      // marking the request APPROVED, so both timers start together.
      if (approved &&
          masterPassword != null &&
          masterPassword.isNotEmpty &&
          !databaseService.isDecoyMode) {
        try {
          final api = await _getDriveApi();
          final existingBackup = await _findBackupFile(api);
          await backup(
            forceEmpty: existingBackup == null,
            masterPassword: masterPassword,
          );
        } catch (_) {}
      }

      final now = DateTime.now();
      final approvedAt = now.millisecondsSinceEpoch;
      final sessionExpiresAt = approvedAt + (30 * 60 * 1000); // Strict 30-minute session

      Map<String, dynamic>? requestSealedKey;
      if (approved && masterPassword != null && masterPassword.isNotEmpty) {
        final salt = enc.SecureRandom(16).bytes;
        final iv = enc.SecureRandom(16).bytes;
        final derived = _deriveKeyFromSecret(requestId, salt);
        final key = enc.Key(derived);
        final encrypter = enc.Encrypter(enc.AES(key, mode: enc.AESMode.cbc));
        final encrypted = encrypter.encrypt(masterPassword, iv: enc.IV(iv));
        requestSealedKey = {
          'salt': base64Encode(salt),
          'iv': base64Encode(iv),
          'ciphertext': encrypted.base64,
        };
      }

      final payloadMap = <String, dynamic>{
        'requestId': requestId,
        'status': approved ? 'APPROVED' : 'DENIED',
        'sessionStartTime': approvedAt,
        'approvedAt': approvedAt,
        'expiresAt': sessionExpiresAt,
        'device': deviceName ?? 'Windows PC (TetherPass Extension)',
        'approvedByDevice': 'TetherPass Mobile Client',
      };
      if (requestSealedKey != null) {
        payloadMap['request_sealed_key'] = requestSealedKey;
      }

      await uploadTextFile(accessRequestFileName, jsonEncode(payloadMap));

      if (approved) {
        await recordActiveSession(
          sessionId: requestId,
          deviceName: deviceName ?? 'Windows PC (TetherPass Extension)',
          authMode: 'PUSH',
          createdAt: approvedAt,
          expiresAt: sessionExpiresAt,
        );
      }

      return true;
    } catch (_) {
      return false;
    }
  }

  // ─── Active Desktop Sessions Management ────────────────────────────────────

  /// Fetches all active and recent desktop sessions from Google Drive.
  /// Merges records from activeSessionsFileName and accessRequestFileName.
  Future<List<Map<String, dynamic>>> getActiveDesktopSessions() async {
    if (!isSignedIn) return [];
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      final Map<String, Map<String, dynamic>> sessionMap = {};

      // 1. Fetch both active sessions and access request files concurrently in parallel
      final downloads = await Future.wait([
        downloadTextFile(activeSessionsFileName),
        downloadTextFile(accessRequestFileName),
      ]);
      final text = downloads[0];
      final reqText = downloads[1];

      if (text != null && text.trim().isNotEmpty) {
        try {
          final data = jsonDecode(text) as Map<String, dynamic>;
          final list = (data['sessions'] as List<dynamic>?) ?? [];
          for (final item in list) {
            if (item is Map) {
              final map = Map<String, dynamic>.from(item);
              final id = map['sessionId'] as String? ?? '';
              final sStatus = (map['status'] as String? ?? 'ACTIVE').toUpperCase();
              final sExpires = (map['expiresAt'] as num?)?.toInt() ?? 0;
              // Ignore any session that is locked, terminated, revoked, or expired
              if (sStatus == 'LOCKED' || sStatus == 'TERMINATED' || sStatus == 'REVOKED' || (sExpires > 0 && now > sExpires)) {
                continue;
              }
              if (id.isNotEmpty) {
                sessionMap[id] = map;
              }
            }
          }
        } catch (_) {}
      }

      // 2. Synthesize/merge from card_vault_access_request.json (Push & QR approvals)
      if (reqText != null && reqText.trim().isNotEmpty) {
        try {
          final req = jsonDecode(reqText) as Map<String, dynamic>;
          final reqId = req['requestId'] as String? ?? '';
          final status = (req['status'] as String? ?? '').toUpperCase();
          final approvedAt = (req['approvedAt'] as num?)?.toInt() ?? (req['timestamp'] as num?)?.toInt() ?? 0;
          final expiresAt = (req['expiresAt'] as num?)?.toInt() ?? 0;
          final device = req['device'] as String? ?? 'Windows PC (TetherPass Extension)';

          if (status == 'LOCKED' || status == 'REVOKED' || status == 'TERMINATED') {
            // Extension is locked! Instantly remove matching/all sessions from mobile
            sessionMap.removeWhere((key, val) =>
                reqId.isEmpty ||
                key == reqId ||
                key.startsWith('req_') ||
                val['authMode'] == 'PUSH' ||
                val['authMode'] == 'QR');
          } else if (status == 'APPROVED' && expiresAt > now && reqId.isNotEmpty) {
            if (!sessionMap.containsKey(reqId)) {
              sessionMap[reqId] = {
                'sessionId': reqId,
                'deviceName': device,
                'authMode': 'PUSH',
                'createdAt': approvedAt > 0 ? approvedAt : (expiresAt - 30 * 60 * 1000),
                'expiresAt': expiresAt,
                'status': 'ACTIVE',
              };
            }
          }
        } catch (_) {}
      }

      // 3. Compute active status and minutes remaining for each session (Push approvals)
      // Any session that is locked, terminated, revoked, or expired is completely removed!
      final List<Map<String, dynamic>> results = [];
      for (final s in sessionMap.values) {
        final expiresAt = (s['expiresAt'] as num?)?.toInt() ?? 0;
        final rawStatus = (s['status'] as String? ?? 'ACTIVE').toUpperCase();
        final bool isExpired = now > expiresAt;
        final bool isTerminated = rawStatus == 'TERMINATED' || rawStatus == 'REVOKED' || rawStatus == 'LOCKED';
        final bool isActive = !isTerminated && !isExpired;

        // As soon as a session is locked or terminated, immediately remove it from mobile
        if (!isActive) continue;

        s['isCurrentlyActive'] = true;
        s['status'] = 'ACTIVE';
        final remaining = ((expiresAt - now) / 60000).ceil();
        s['minutesRemaining'] = remaining > 0 ? remaining : 0;
        results.add(s);
      }

      // Sort: Active sessions first, then by createdAt descending
      results.sort((a, b) {
        final aActive = a['isCurrentlyActive'] == true ? 1 : 0;
        final bActive = b['isCurrentlyActive'] == true ? 1 : 0;
        if (aActive != bActive) return bActive.compareTo(aActive);
        final aCreated = (a['createdAt'] as num?)?.toInt() ?? 0;
        final bCreated = (b['createdAt'] as num?)?.toInt() ?? 0;
        return bCreated.compareTo(aCreated);
      });

      return results;
    } catch (_) {
      return [];
    }
  }

  /// Records an active desktop session on Drive
  Future<bool> recordActiveSession({
    required String sessionId,
    required String deviceName,
    required String authMode,
    required int createdAt,
    required int expiresAt,
  }) async {
    if (!isSignedIn) return false;
    try {
      List<dynamic> sessionList = [];
      final text = await downloadTextFile(activeSessionsFileName);
      if (text != null && text.trim().isNotEmpty) {
        try {
          final data = jsonDecode(text) as Map<String, dynamic>;
          sessionList = (data['sessions'] as List<dynamic>?) ?? [];
        } catch (_) {}
      }

      sessionList.removeWhere((s) => s is Map && s['sessionId'] == sessionId);
      sessionList.insert(0, {
        'sessionId': sessionId,
        'deviceName': deviceName,
        'authMode': authMode,
        'sessionStartTime': createdAt,
        'createdAt': createdAt,
        'expiresAt': expiresAt,
        'status': 'ACTIVE',
      });

      if (sessionList.length > 20) {
        sessionList = sessionList.sublist(0, 20);
      }

      await uploadTextFile(activeSessionsFileName, jsonEncode({
        'version': 1,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
        'sessions': sessionList,
      }));
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Terminates a specific desktop session from the mobile phone
  Future<bool> terminateDesktopSession(String sessionId) async {
    if (!isSignedIn) return false;
    try {
      final now = DateTime.now().millisecondsSinceEpoch;

      // 1. Remove from card_vault_active_sessions.json
      List<dynamic> sessionList = [];
      final text = await downloadTextFile(activeSessionsFileName);
      if (text != null && text.trim().isNotEmpty) {
        try {
          final data = jsonDecode(text) as Map<String, dynamic>;
          sessionList = (data['sessions'] as List<dynamic>?) ?? [];
        } catch (_) {}
      }

      for (final s in sessionList) {
        if (s is Map && s['sessionId'] == sessionId) {
          s['status'] = 'TERMINATED';
          s['terminatedAt'] = now;
        }
      }

      await uploadTextFile(activeSessionsFileName, jsonEncode({
        'version': 1,
        'updatedAt': now,
        'sessions': sessionList,
      }));

      // 2. Clear / Revoke corresponding access request file
      final reqClear = jsonEncode({
        'requestId': sessionId,
        'status': 'LOCKED',
        'message': 'Session terminated from TetherPass mobile application.',
        'locked_at': now,
      });
      await uploadTextFile(accessRequestFileName, reqClear);

      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Terminates all desktop sessions from the mobile phone
  Future<bool> terminateAllDesktopSessions() async {
    if (!isSignedIn) return false;
    try {
      final now = DateTime.now().millisecondsSinceEpoch;

      // 1. Mark all sessions terminated in card_vault_active_sessions.json
      List<dynamic> sessionList = [];
      final text = await downloadTextFile(activeSessionsFileName);
      if (text != null && text.trim().isNotEmpty) {
        try {
          final data = jsonDecode(text) as Map<String, dynamic>;
          sessionList = (data['sessions'] as List<dynamic>?) ?? [];
        } catch (_) {}
      }

      for (final s in sessionList) {
        if (s is Map) {
          s['status'] = 'TERMINATED';
          s['terminatedAt'] = now;
        }
      }

      await uploadTextFile(activeSessionsFileName, jsonEncode({
        'version': 1,
        'updatedAt': now,
        'sessions': sessionList,
      }));

      // 2. Revoke access request record
      final reqClear = jsonEncode({
        'status': 'REVOKED',
        'message': 'All desktop sessions terminated from TetherPass mobile application.',
        'revoked_at': now,
      });
      await uploadTextFile(accessRequestFileName, reqClear);

      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Extends a specific desktop session by [additionalMinutes] (default 15 minutes)
  Future<bool> extendDesktopSession(String sessionId, {int additionalMinutes = 15}) async {
    if (!isSignedIn) return false;
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      final addMs = additionalMinutes * 60 * 1000;

      // 1. Fetch both active sessions and access request files concurrently
      final downloads = await Future.wait([
        downloadTextFile(activeSessionsFileName),
        downloadTextFile(accessRequestFileName),
      ]);
      final text = downloads[0];
      final reqText = downloads[1];

      List<dynamic> sessionList = [];
      if (text != null && text.trim().isNotEmpty) {
        try {
          final data = jsonDecode(text) as Map<String, dynamic>;
          sessionList = (data['sessions'] as List<dynamic>?) ?? [];
        } catch (_) {}
      }

      Map<String, dynamic>? reqData;
      if (reqText != null && reqText.trim().isNotEmpty) {
        try {
          reqData = jsonDecode(reqText) as Map<String, dynamic>;
        } catch (_) {}
      }

      // Determine current base expiry from sessionList or reqData
      int currentMaxExp = now;
      for (final s in sessionList) {
        if (s is Map && s['sessionId'] == sessionId) {
          final exp = (s['expiresAt'] as num?)?.toInt() ?? 0;
          if (exp > currentMaxExp) currentMaxExp = exp;
        }
      }
      if (reqData != null && (reqData['requestId'] == sessionId || reqData['status'] == 'APPROVED')) {
        final exp = (reqData['expiresAt'] as num?)?.toInt() ?? 0;
        if (exp > currentMaxExp) currentMaxExp = exp;
      }

      final newExpiresAt = currentMaxExp + addMs;

      // Update sessionList
      bool foundInList = false;
      for (final s in sessionList) {
        if (s is Map && s['sessionId'] == sessionId) {
          foundInList = true;
          s['expiresAt'] = newExpiresAt;
          s['status'] = 'ACTIVE';
          s['extendedAt'] = now;
        }
      }
      if (!foundInList) {
        sessionList.add({
          'sessionId': sessionId,
          'deviceName': reqData?['device'] ?? 'Windows PC (TetherPass Extension)',
          'authMode': 'PUSH',
          'createdAt': reqData?['approvedAt'] ?? reqData?['timestamp'] ?? now,
          'expiresAt': newExpiresAt,
          'status': 'ACTIVE',
          'extendedAt': now,
        });
      }

      // Update access request if active
      if (reqData != null && (reqData['requestId'] == sessionId || reqData['status'] == 'APPROVED')) {
        reqData['expiresAt'] = newExpiresAt;
        reqData['status'] = 'APPROVED';
        reqData['extendedAt'] = now;
      }

      // Save both in parallel
      final uploads = <Future<dynamic>>[
        uploadTextFile(activeSessionsFileName, jsonEncode({
          'version': 1,
          'updatedAt': now,
          'sessions': sessionList,
        }))
      ];
      if (reqData != null) {
        uploads.add(uploadTextFile(accessRequestFileName, jsonEncode(reqData)));
      }
      await Future.wait(uploads);

      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }

  static Uint8List _deriveKeyFromSecret(String secret, Uint8List salt) {
    var hash = Hmac(sha256, utf8.encode(secret)).convert(salt).bytes;
    for (int i = 0; i < 9999; i++) {
      hash = Hmac(sha256, utf8.encode(secret)).convert(hash).bytes;
    }
    return Uint8List.fromList(hash);
  }

  Future<String?> _findNamedFile(drive.DriveApi api, String fileName) async {
    try {
      final list = await api.files.list(
        spaces: 'appDataFolder',
        q: "name = '$fileName' and trashed = false",
        orderBy: 'modifiedTime desc',
        $fields: 'files(id, name)',
      );
      final files = list.files;
      if (files == null || files.isEmpty) return null;
      return files.first.id;
    } catch (_) {
      return null;
    }
  }

  // ─── Helpers ──────────────────────────────────────────────────────────────

  Future<String?> _findBackupFile(drive.DriveApi api) async {
    final list = await api.files.list(
      spaces: 'appDataFolder',
      q: "name = '$_backupFileName'",
      $fields: 'files(id, name)',
    );
    final files = list.files;
    if (files == null || files.isEmpty) return null;
    return files.first.id;
  }
}

class _GoogleAuthClient extends http.BaseClient {
  final Map<String, String> _headers;
  final http.Client _inner = http.Client();

  _GoogleAuthClient(this._headers);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.headers.addAll(_headers);
    return _inner.send(request);
  }
}
