# Google Play Console Readiness & Data Safety Guide

Use this reference when completing the Google Play Console **Data Safety**, **App Content**, and **Release** forms for TetherPass.

---

## 1. Privacy Policy URL
- **Hosted Policy:** `https://github.com/oprasannakumar/TetherPass/blob/main/PRIVACY_POLICY.md` (or enable GitHub Pages on `main` to serve it as HTML).
- **In-App Link:** Available in **Settings → Privacy & Legal → Privacy Policy**.

---

## 2. Play Data Safety Form Declarations

TetherPass does **not** operate developer servers, ads, or analytics. When Google Sign-In / Drive Sync is enabled, data is transmitted directly between the user's device and Google's APIs (`drive.appdata`), encrypted in transit (HTTPS/TLS) and encrypted at rest (AES-256-GCM).

| Data Category | Data Type | Collected / Shared | Purpose | Encrypted in Transit | User Deletion |
|---|---|---|---|---|---|
| **Personal info** | Name, Email address | Collected (on Google Sign-In) | App functionality (display linked Google account for Drive Sync) | Yes | Yes (**Settings → Delete Cloud & Account Data**) |
| **Financial info** | Credit/debit card numbers, CVVs, expiry dates, bank account numbers, IFSC codes | Stored locally & optionally in user's own encrypted Google Drive `appDataFolder` | App functionality (password/card vault & autofill) | Yes | Yes (local wipe + cloud delete) |
| **User credentials & secrets** | Stored website usernames, passwords, URLs, 2FA TOTP secrets | Stored locally & optionally in user's own encrypted Google Drive `appDataFolder` | App functionality (credential manager, TOTP & autofill) | Yes | Yes (**Wipe Local Vault** + **Delete Cloud & Account Data**) |
| **Password breach check (k-Anonymity)** | 5-character SHA-1 hash prefix (not plaintext password) | Transmitted ephemerally to `api.pwnedpasswords.com` when user runs Breach Watch | App functionality (optional breach check) | Yes | N/A (not stored by third party) |
| **App info & performance / Device IDs** | App-generated device ID (`DeviceIdentityService`) | Stored in user's `appDataFolder` (`tetherpass_devices.json`) | App functionality (multi-device extension sync & remote wipe) | Yes | Yes (**Settings → Delete Cloud & Account Data**) |
| **Photos / Videos** | Camera frames (ephemeral, on-device only) | **Not collected / Not transmitted** | On-device OCR & QR scanning | N/A | N/A |

- **Data encrypted in transit:** Yes (HTTPS/TLS).
- **Users can request data deletion:** Yes — in-app via **Settings → Delete Cloud & Account Data** (deletes all `appDataFolder` files + disconnects Google OAuth).

---

## 3. Sensitive Permissions & Core Feature Declarations
- **`CAMERA`:** User-initiated card OCR (on-device ML Kit) and QR code scanning (2FA TOTP & desktop extension pairing).
- **`NFC`:** User-initiated contactless card reading during Add/Edit Card.
- **`BIND_AUTOFILL_SERVICE` (`CardVaultAutofillService`):** Opt-in Android Autofill provider for credentials and payment cards. Disclosed in Settings and enabled explicitly by the user in Android System Settings.

---

## 4. Release Signing & `targetSdk` Checklist (Before Play Upload)
1. `android/app/build.gradle.kts` explicitly pins `compileSdk = 36`, `minSdk = 24`, and `targetSdk = 36`.
2. Create an upload keystore and `android/key.properties` (excluded from git via `.gitignore`):
   ```properties
   storePassword=YOUR_STORE_PASSWORD
   keyPassword=YOUR_KEY_PASSWORD
   keyAlias=upload
   storeFile=upload-keystore.jks
   ```
   `build.gradle.kts` automatically signs `release` builds with `signingConfigs.release` whenever `android/key.properties` is present.
3. Build an Android App Bundle for Play Console:
   ```bash
   flutter build appbundle --release
   ```
