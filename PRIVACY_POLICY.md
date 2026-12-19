# TetherPass Privacy Policy

**Effective Date:** December 20, 2026  
**Developer:** Prasanna Kumar (`oprasannakumar`)  
**Repository:** https://github.com/oprasannakumar/TetherPass

TetherPass ("the App") is a privacy-first password, payment card, and bank account vault with an optional companion Chrome/Edge browser extension. We do not operate backend servers, serve ads, sell data, or collect analytics.

---

## 1. Data Stored Locally on Your Device
All vault entries you create—including payment card numbers, CVVs, expiration dates, bank account numbers, IFSC codes, login credentials, and 2FA TOTP secrets—are encrypted locally on your device using **AES-256-GCM** with per-record random 12-byte IVs.
- Local encryption keys are stored in hardware-backed Android Keystore (`FlutterSecureStorage`).
- Master Passkeys, Duress PINs, and Recovery Keys are never stored in plaintext; only salted **PBKDF2-HMAC-SHA256** hashes are saved locally.
- The developer has **zero access** to your local vault data.

## 2. Google Sign-In & Google Drive App Data (`drive.appdata`)
If you optionally sign in with Google for cloud backup or browser extension tethering:
- **Identity Data:** Your Google account email, display name, and profile photo are read strictly to display your linked account in the App and extension.
- **Cloud Storage:** Encrypted vault backups (`V3`, encrypted with **PBKDF2-HMAC-SHA256 600,000 iterations + AES-256-GCM**) containing your stored credentials (usernames, passwords, website URLs, 2FA TOTP secrets, payment cards, and bank details) and device-pairing/approval files are stored exclusively inside your own Google Drive's hidden `appDataFolder` (`https://www.googleapis.com/auth/drive.appdata`).
- TetherPass never accesses your other Google Drive files and never sends your vault data to developer-owned or advertising servers. The only third-party network request is the optional HaveIBeenPwned k-Anonymity prefix lookup described in Section 2.1.

## 2.1 Optional Breach Check (HaveIBeenPwned k-Anonymity)
When you run a password breach check, only the **first 5 characters of the SHA-1 hash** of the password are transmitted over HTTPS to `api.pwnedpasswords.com/range/` using k-Anonymity. Your plaintext password and full hash never leave your device.

## 3. Sensitive Device Permissions
- **Camera (`CAMERA`):** Used strictly on-demand when you initiate a card OCR scan (processed locally on-device via Google ML Kit) or scan a QR code (2FA TOTP setup or desktop extension pairing). No images or video are saved or uploaded.
- **NFC (`NFC`):** Used strictly on-demand when you tap a contactless payment card to read public card number/expiry metadata locally.
- **Biometrics (`USE_BIOMETRIC`):** Handled by Android's system `BiometricPrompt`. Biometric templates never leave your device's secure hardware.
- **Android Autofill Service (`BIND_AUTOFILL_SERVICE`):** Opt-in via Android System Settings to autofill your saved credentials/cards into apps and browsers. Data is only populated while the vault is unlocked in memory.

## 4. Data Retention & Account/Cloud Deletion
You are in full control of your data at all times:
- **Delete Cloud & Account Data:** In the TetherPass app, open **Settings → Delete Cloud & Account Data** to permanently delete all encrypted backups, device registrations, and extension pairing/session files from your Google Drive `appDataFolder` and revoke Google Sign-In access.
- **Delete Local Vault:** Use **Settings → Wipe Local Vault** or uninstall the app to remove all local encrypted data and Keystore keys.

## 5. Contact
For privacy questions or data deletion assistance, open an issue on GitHub:  
https://github.com/oprasannakumar/TetherPass/issues
