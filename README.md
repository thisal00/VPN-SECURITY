<div align="center">

# Secure+ Cyber Shield (WARP VPN & Network Radar)

**Privacy-first WireGuard/AmneziaWG VPN client and real-time Android network security suite built with Flutter and Kotlin.**

[![Flutter](https://img.shields.io/badge/Flutter-3.41+-02569B?logo=flutter)](https://flutter.dev/)
[![Protocol](https://img.shields.io/badge/Tunnel-WireGuard%20%2F%20AmneziaWG-00D4FF)](#security-architecture)
[![Android](https://img.shields.io/badge/Android-SDK%2024%2B-3DDC84?logo=android)](#getting-started)
[![CI](https://img.shields.io/badge/Build-Release%20Verified-10B981)](#verification)

</div>

---

## Security Architecture

- **Zero Hardcoded Private Keys or API Secrets**: Every device generates an on-device Curve25519 key pair using native AmneziaWG (`KeyPair()`) and registers only the **public key** with Cloudflare WARP.
- **Hardware-Backed Key Storage**: Registration keys and identity metadata are stored in Android Hardware Keystore via `flutter_secure_storage` (`EncryptedSharedPreferences`), with `android:allowBackup="false"` and ProGuard/R8 shrinking enabled.
- **Handshake-Verified Tunnel State**: The UI only reports `PROTECTED` after confirming a real WireGuard handshake (`latestHandshakeEpochMillis > 0`) from the native tunnel backend, with automatic multi-port failover (`2408`, `500`, `1701`, `4500`, `894`).
- **HTTPS-Only Telemetry**: IP intelligence, Cloudflare Trace verification, and cell-tower geolocation queries use TLS/HTTPS endpoints exclusively—no cleartext HTTP traffic.

---

## Features

| Module | What It Does |
| :--- | :--- |
| **WARP WireGuard VPN** | One-tap encrypted tunnel, live native RX/TX speed chart, endpoint selector with latency tester, real-time tunnel handshake logs, and Cloudflare DNS modes (`1.1.1.2` Malware, `1.1.1.3` Family, `1.1.1.1` Standard). |
| **Wi-Fi Audit & In-App Connect** | Audits active Wi-Fi encryption (WPA3/WPA2/WPA/WEP/Open), DNS integrity, Evil Twin APs, and 1.1.1.1 TLS certificate validity. Tap any nearby network to join directly from inside the app with optional auto-VPN protection. |
| **Cellular Tower Radar** | Queries Android `TelephonyManager` for real serving and neighboring cells (`CID`, `TAC`, `PCI`, `ARFCN`, `RSRP`, `RSRQ`, `SINR`, `Timing Advance`), resolves tower coordinates via BeaconDB / OpenCellDB, plots Timing Advance rings, and graphs live dBm samples. |
| **Spy Camera Detector** | Combines nearby Wi-Fi camera SSID / vendor MAC OUI inspection with a local `/24` LAN scan for open RTSP (`554`) and IP camera ports (`8000`, `37777`, `8080`). |
| **IP & Network Intelligence** | Queries `1.1.1.1/cdn-cgi/trace` and HTTPS GeoIP (`ipwho.is` / `ipapi.co`) to verify `warp=on` status, Cloudflare edge datacenter (`colo`), ISP/ASN, and TLS round-trip latency. |
| **System Kill Switch & Logs** | Direct integration with Android's System VPN Settings (`Always-on VPN` & `Block connections without VPN`) plus copyable tunnel event logs. |

---

## Project Layout

```text
lib/
├── main.dart                     # App shell, VPN dashboard, endpoint selector
├── vpn_controller.dart           # Handshake-verified VPN state & native stats
├── warp_api.dart                 # Curve25519 keygen & Cloudflare WARP registration
├── warp_config.dart              # wg-quick config builder & multi-port failover
├── warp_storage.dart             # Android Keystore encrypted identity & settings
├── wifi_security_service.dart    # Wi-Fi radio details, TLS/DNS audit & connect API
├── wifi_scanner_screen.dart      # Wi-Fi Audit UI & in-app Connect bottom sheet
├── cellular_tracker_screen.dart  # Real TelephonyManager radar, map & tower lookup
├── spy_camera_detector.dart      # Wi-Fi OUI/SSID + LAN RTSP port scanner
├── network_intel_screen.dart     # HTTPS IP intel & Cloudflare WARP trace check
├── security_logs_screen.dart     # Live tunnel & handshake log viewer
├── settings_screen.dart          # DNS filtering, kill switch link & key reset
└── ui/cyber_theme.dart           # Shared glassmorphic Cyber UI components
```

---

## Getting Started

```bash
flutter pub get
flutter analyze lib test
flutter test
flutter build apk --release
```

Install the generated release APK on an Android device (API 24+):

```bash
flutter install --release
```

## Verification

- `flutter analyze --no-pub lib test` — 0 issues
- `flutter test --no-pub` — 5/5 tests passing
- `flutter build apk --release` — built `build/app/outputs/flutter-apk/app-release.apk`
