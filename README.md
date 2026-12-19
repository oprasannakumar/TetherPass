# 🛡️ TetherPass

> **Zero-Knowledge Password, Payment Card & Bank Account Manager with Biometric Security and Mobile-Tethered Desktop Autofill**

TetherPass is a privacy-first vault for managing logins & passwords, credit cards, debit cards, bank accounts (with multiple IFSC codes), and credentials. Local vault fields are encrypted with **AES-256-GCM** using a per-record random 12-byte IV, and cloud/offline V3 backups use **PBKDF2-HMAC-SHA256 (600,000 iterations)** with AES-256-GCM envelope encryption.

TetherPass includes a companion **Manifest V3 Browser Extension** for Windows, allowing seamless webpage and app autofill gated by real-time biometric authorization from your phone.

---

## 📦 Downloads & Releases

### 📱 Android Mobile App
- **⬇️ Direct Download APK**: [**TetherPass.apk (Latest)**](https://github.com/oprasannakumar/TetherPass/releases/latest/download/TetherPass.apk)

### 💻 Chrome / Edge Browser Extension
- **⬇️ Direct Download Extension ZIP**: [**TetherPass-Browser-Extension-v1.2.2.zip**](https://github.com/oprasannakumar/TetherPass/releases/latest/download/TetherPass-Browser-Extension-v1.2.2.zip)
- *(Also bundled directly inside the Android app under **Browser Extension → Send to PC / Download (.zip)** for offline setup!)*

🏷️ **Release Notes & All Versions**: [GitHub Releases Page](https://github.com/oprasannakumar/TetherPass/releases)

---

## 🚀 Key Features

### 📱 Android Mobile Application (Flutter)
- **Zero-Knowledge Encryption**: AES-256-CBC local encryption with user-controlled Master Password and Recovery Key.
- **Biometric Authentication**: Fingerprint / Face Unlock gating vault access and desktop extension pairing.
- **Secure Scrambled Keyboard**: Custom built-in password keyboard that blocks third-party keyboards/clipboard/predictions and scrambles keys (`Random.secure()`) every time it opens, with an optional **Auto-Shuffle** mode and a Settings toggle to enable/disable.
- **Embedded Browser Extension Package**: Export or share the ready-to-load Chrome/Edge/Brave extension `.zip` directly from the mobile app without needing GitHub.
- **Password & Credential Manager**: Store website URLs, usernames, passwords, and secure notes with automatic domain matching.
- **Multi-Account NetBanking**: Add multiple bank account numbers and corresponding IFSC codes in a single form with swipe-to-delete.
- **Card Scanner & NFC**: Card number extraction via Google ML Kit OCR and contactless NFC reading.
- **Encrypted Google Drive Sync**: Automatic cloud sync using Google Drive's hidden `drive.appdata` folder.
- **Offline Backups**: Password-protected encrypted JSON exports (`TetherPass_Backup_YYYYMMDD_HHMMSS.json`).
- **Native Android Autofill Service**: Autofills credentials and payments directly across Android apps (e.g., Amazon) and browsers.
- **Interactive Spotlight Tour**: Step-by-step user walkthrough explaining all security controls.

### 💻 Windows Browser Extension (Chrome & Edge MV3)
- **Webpage & Domain Autofill**: Suggests matching credentials and payment cards tailored specifically to the active site.
- **Real-Time Mobile Push Confirmation**: Clicking sync sends an instant confirmation pop-up directly to your phone.
- **Multi-Device Smart Routing**: If you use TetherPass on multiple phones, choose which device receives the prompt, or broadcast to all.
- **Volatile RAM Cache**: Plaintext passwords and cards are stored strictly in memory and wiped immediately when your mobile vault locks or expires.

---

## 🔒 Security Architecture & Threat Model

- **Local Storage:** Sensitive fields are encrypted with **AES-256-GCM** (per-record random 12-byte IV) using a hardware-backed device key in Android Keystore (`FlutterSecureStorage`).
- **Backups & Cloud Sync (V3):** Encrypted with **PBKDF2-HMAC-SHA256 (600,000 iterations)** and **AES-256-GCM** envelope encryption. Legacy V1/V2 decryption is retained for backward compatibility.
- **Residual Risks:**
  - *Rooted / Compromised Device:* Because the local vault key is stored in Android Keystore rather than derived from the Master Password, an attacker with full root + Keystore extraction on a compromised device could decrypt local SQLite data.
  - *Google Drive Control Plane:* The extension ↔ phone handshake uses files in Google Drive's `drive.appdata` folder; compromise of the Google account or OAuth token exposes handshake metadata.

```
┌─────────────────────────────────┐               ┌─────────────────────────────────┐
│     Windows Browser Extension   │               │       TetherPass Mobile App     │
│  - Volatile RAM Cache only      │               │  - Master Password + Biometrics │
│  - Manifest V3 Service Worker   │               │  - AES-256-CBC Zero-Knowledge   │
└────────────────┬────────────────┘               └────────────────┬────────────────┘
                 │                                                 │
                 │ 1. Request Sync ("PENDING")                     │
                 ├─────────────────────────┐     ┌─────────────────┤
                 │                         ▼     ▼                 │
                 │                   Google Drive                  │
                 │         (card_vault_access_request.json)        │
                 │                         ▲     │                 │
                 │ 4. Read Approval        │     │ 2. Detect Alert │
                 ├─────────────────────────┘     └─────────────────┤
                 │                                                 │
                 │                                3. Approve with  │
                 │                                   Fingerprint   │
                 ▼                                                 ▼
       [ Decrypt & Autofill ]                             [ Session Active ]
```

---

## 📂 Repository Structure

```text
card_vault/
├── android/                 # Native Android Gradle configuration & Autofill service
├── assets/                  # Offline BIN card identification database
├── lib/                     # Flutter architecture
│   ├── models/              # VaultItem, BankAccount, CardTier
│   ├── screens/             # Home, Unlock, Settings, Browser Extension, Onboarding
│   ├── services/            # Crypto, Database, Drive, Biometric Auth, Device Identity
│   └── widgets/             # Spotlight tour, custom credit card widgets
├── browser_extension/       # Manifest V3 Chrome / Edge Windows Companion
│   ├── icons/               # Extension icons
│   ├── manifest.json        # Manifest V3 config with OAuth2
│   ├── background.js        # RAM cache & mobile session manager
│   ├── content.js           # Floating inline autofill suggestion chips
│   ├── content.css          # Autofill chip styling
│   ├── crypto_utils.js      # Pure WebCrypto AES-256-CBC PBKDF2 decryption
│   ├── drive_client.js      # Google Drive API v3 client
│   ├── popup.html           # Modern extension popup interface
│   ├── popup.js             # Real-time push handshake controller
│   └── test_payment_page.html # Offline verification demo form
├── pubspec.yaml             # Flutter dependencies
└── README.md
```

---

## 🛠️ Getting Started

### 1. Mobile App Setup (Android)

**Prerequisites:**
- Flutter SDK (>= 3.0.0)
- Android SDK (API 34)
- JDK 17

**Build & Run:**
```bash
# Clone the repository
git clone https://github.com/oprasannakumar/TetherPass.git
cd TetherPass

# Install dependencies
flutter pub get

# Run on connected Android device
flutter run

# Build release APK (universal)
flutter build apk --release

# Build optimized split-per-ABI APKs (~44 MB for arm64-v8a)
flutter build apk --release --split-per-abi
```

### 2. Browser Extension Setup (Windows Chrome / Edge)

1. Open your browser and navigate to `chrome://extensions/` (or `edge://extensions/`).
2. Toggle **Developer mode** (top right) to **ON**.
3. Click **Load unpacked** and select the `browser_extension` folder inside this repository.
4. Pin the **CardVault** icon (`CV`) to your browser toolbar.

---

## 📜 License

This project is licensed under the MIT License - see the LICENSE file for details.
