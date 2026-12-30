# Security Policy

## Cryptographic & Storage Model

1. **Key Generation**: Curve25519 key pairs are generated strictly on-device via `org.amnezia.awg.crypto.KeyPair`. Only the public key is transmitted to Cloudflare's registration API (`https://api.cloudflareclient.com/v0a2158/reg`); private keys never leave the device.
2. **Encrypted At-Rest Storage**: Tunnel credentials and preferences are stored using Android Hardware Keystore-backed `EncryptedSharedPreferences` (`flutter_secure_storage`). Android cloud backup is explicitly disabled (`android:allowBackup="false"`).
3. **Transport Security**: All IP intelligence, Cloudflare Trace verification, and cell-tower lookup requests use HTTPS/TLS.
4. **Tunnel Verification**: Connection status transitions to `PROTECTED` only after observing a non-zero WireGuard handshake timestamp (`latestHandshakeEpochMillis > 0`) from the native tunnel backend.
5. **Release Hardening**: Release builds enable R8 code shrinking, resource shrinking, and ProGuard obfuscation rules (`android/app/proguard-rules.pro`).

## Reporting a Vulnerability

If you discover a security issue or privacy leak, please open a private security advisory on GitHub or contact the maintainer directly before disclosing publicly.
