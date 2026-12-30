<div align="center">

# Secure+ Cyber Shield

**Encrypted WireGuard / AmneziaWG VPN & Real-Time Android Network Security Suite**

[![CI/CD](https://github.com/thisal00/VPN-SECURITY/actions/workflows/flutter_ci.yml/badge.svg)](https://github.com/thisal00/VPN-SECURITY/actions/workflows/flutter_ci.yml)
[![Flutter](https://img.shields.io/badge/Flutter-3.41%2B-02569B?logo=flutter)](https://flutter.dev/)
[![Protocol](https://img.shields.io/badge/Tunnel-WireGuard%20%2F%20AmneziaWG-00D4FF)](#architecture)
[![Platform](https://img.shields.io/badge/Android-API%2024%2B-3DDC84?logo=android)](#getting-started)
[![Security](https://img.shields.io/badge/Keystore-Hardware%20AES--256-10B981)](SECURITY.md)

</div>

---

## Overview

**Secure+ Cyber Shield** combines a Cloudflare WARP WireGuard/AmneziaWG VPN tunnel with on-device RF, Wi-Fi, LAN, and egress diagnostics—built with Flutter, native Android Kotlin (`TelephonyManager`, `WifiManager`, `VpnService`), and hardware-backed key storage.

Unlike wrapper apps that rely on shared static keys or simulated radar screens, every module uses live device APIs and cryptographic verification:

- **Handshake-Verified VPN**: Generates Curve25519 keys on-device, registers only the public key with Cloudflare WARP, verifies an actual WireGuard handshake (`latestHandshakeEpochMillis > 0`), and fails over across multiple UDP ports (`2408`, `500`, `1701`, `4500`, `894`).
- **Real Cell Tower Radar**: Queries Android `TelephonyManager` for serving and neighboring cells (`CID`, `TAC`, `PCI`, `ARFCN`, `RSRP`, `RSRQ`, `SINR`, `Timing Advance`) and resolves real tower coordinates via **BeaconDB** and **OpenCellDB**.
- **In-App Wi-Fi Audit & Connect**: Audits active Wi-Fi encryption (WPA3/WPA2/WEP/Open), DNS integrity, Evil Twin APs, and `1.1.1.1` TLS certificates—and lets you join nearby Wi-Fi networks directly from inside the app.
- **Covert Camera Scanner**: Scans nearby Wi-Fi camera SSIDs / vendor MAC OUIs and probes private `/24` LAN subnets for open RTSP (`554`) and IP camera ports (`8000`, `37777`, `8080`).
- **HTTPS Egress & WARP Verification**: Confirms `warp=on` directly with Cloudflare Trace (`https://1.1.1.1/cdn-cgi/trace`) alongside ISP, ASN, edge datacenter (`colo`), and TLS round-trip latency.

---

## Architecture

```mermaid
flowchart LR
    UI["Flutter Cyber UI\n(VPN • Signals • Spy Cam • IP Intel • Settings)"] --> VC["VpnController\n(Handshake & Stats Loop)"]
    UI --> WS["WifiSecurityService\n(DNS, TLS, Evil Twin Audit)"]
    UI --> CT["CellularTracker\n(RF Telemetry & Radar)"]

    VC -->|"MethodChannel / EventChannel"| AWG["WireguardFlutterPlugin (Kotlin)\nCurve25519 KeyPair + GoBackend"]
    AWG -->|"Android VpnService"| CF["Cloudflare WARP Anycast\n(UDP 2408 / 500 / 1701 / 4500 / 894)"]

    VC -->|"AES-256 Encrypted"| KS["Android Hardware Keystore\n(flutter_secure_storage)"]
    WS -->|"MethodChannel"| NAT["MainActivity.kt\nWifiManager & Settings"]
    CT -->|"MethodChannel"| TEL["MainActivity.kt\nTelephonyManager"]
    CT -->|"HTTPS Geolocation"| BDB["BeaconDB & OpenCellDB"]
```

---

## Security Controls

| Control | Implementation |
| :--- | :--- |
| **Zero Embedded Secrets** | No hardcoded WireGuard private keys or API secrets in source; Curve25519 key pairs are generated natively on first connect. |
| **Hardware Keystore** | Tunnel identity and DNS preferences stored in `EncryptedSharedPreferences`; Android cloud backups disabled (`android:allowBackup="false"`). |
| **HTTPS-Only Telemetry** | All IP trace, GeoIP, and cell-lookup calls use HTTPS; cleartext HTTP dependencies removed. |
| **Android Kill Switch** | Direct integration with Android System VPN Settings (`Always-on VPN` and `Block connections without VPN`). |
| **Release Obfuscation** | R8 code shrinking, resource shrinking, and ProGuard rules enabled in release builds (`android/app/proguard-rules.pro`). |

See [SECURITY.md](SECURITY.md) for full details.

---

## Project Structure

```text
lib/
├── main.dart                     # App shell, VPN dashboard, endpoint selector
├── vpn_controller.dart           # Handshake-verified tunnel lifecycle & RX/TX stats
├── warp_api.dart                 # Native Curve25519 keygen & WARP registration
├── warp_config.dart              # wg-quick builder, DNS profiles & port failover
├── warp_storage.dart             # Android Keystore storage & schema migration
├── wifi_security_service.dart    # Native Wi-Fi radio stats, TLS/DNS audit & connect
├── wifi_scanner_screen.dart      # Wi-Fi Audit UI & in-app Connect modal sheet
├── cellular_tracker_screen.dart  # Real TelephonyManager map, telemetry & azimuth
├── spy_camera_detector.dart      # Wi-Fi OUI/SSID + LAN RTSP camera port scanner
├── network_intel_screen.dart     # HTTPS IP intelligence & Cloudflare trace check
├── security_logs_screen.dart     # Live copyable WireGuard & registration logs
├── settings_screen.dart          # DNS filtering, kill switch & identity reset
└── ui/cyber_theme.dart           # Shared glassmorphic Cyber UI design system
```

---

## Getting Started

```bash
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

Install on an Android device (API 24+):

```bash
flutter install --release
```

## Verification

- `flutter analyze` — 0 issues across the entire workspace
- `flutter test` — 11/11 unit & widget tests passing
- `flutter build apk --release` — release APK compiled (`build/app/outputs/flutter-apk/app-release.apk`)
