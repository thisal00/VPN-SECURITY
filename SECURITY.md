# Security Policy

## Cryptographic, Storage & Cross-App Isolation Model

1. **Key Generation**: Curve25519 key pairs are generated strictly on-device via `org.amnezia.awg.crypto.KeyPair`. Only the public key is transmitted to Cloudflare's registration API (`https://api.cloudflareclient.com/v0a2158/reg`); private keys never leave the device.
2. **Config Injection Sanitization**: All WireGuard config fields (`privateKey`, `peerPublicKey`, `ipv4`, `ipv6`, `endpoint`) are validated and stripped of newlines/control characters before `wg-quick` generation (`WarpConfig`).
3. **Encrypted At-Rest Storage & Backup Exclusion**: Tunnel credentials and preferences are stored in Android Hardware Keystore-backed `EncryptedSharedPreferences` (`flutter_secure_storage`). Android cloud backup and device-to-device data extraction are disabled (`android:allowBackup="false"`, `data_extraction_rules.xml`, `backup_rules.xml`).
4. **Cross-App Screen & Touch Isolation**:
   - `FLAG_SECURE` prevents third-party screen recorders and Android Recents thumbnails from leaking public IPs, cell IDs, Wi-Fi SSIDs, and tunnel logs (configurable in Settings).
   - `filterTouchesWhenObscured` blocks tapjacking / overlay attacks from floating `SYSTEM_ALERT_WINDOW` apps.
   - `SafeClipboard` marks copied IPs, GPS coordinates, and logs with `ClipDescription.EXTRA_IS_SENSITIVE` (Android 13+) and auto-clears the clipboard after 60 seconds.
5. **Transport Security (`network_security_config.xml`)**: Cleartext HTTP traffic is blocked globally (`cleartextTrafficPermitted="false"`), and only system root CAs are trusted in release builds.
6. **Handshake-Verified Tunnel**: Connection status transitions to `PROTECTED` only after observing a non-zero WireGuard handshake timestamp (`latestHandshakeEpochMillis > 0`).
7. **Release Hardening**: Release builds enable R8 code shrinking, resource shrinking, and ProGuard obfuscation rules (`android/app/proguard-rules.pro`).

## Reporting a Vulnerability

If you discover a security issue or privacy leak, please open a private security advisory on GitHub or contact the maintainer directly before disclosing publicly.
