<div align="center">

# Secure+ Cyber Shield

**Encrypted WireGuard / AmneziaWG VPN & Real-Time Android Network Security Suite**

[![CI/CD](https://github.com/thisal00/VPN-SECURITY/actions/workflows/flutter_ci.yml/badge.svg)](https://github.com/thisal00/VPN-SECURITY/actions/workflows/flutter_ci.yml)
[![Flutter](https://img.shields.io/badge/Flutter-3.41%2B-02569B?logo=flutter)](https://flutter.dev/)
[![Protocol](https://img.shields.io/badge/Tunnel-WireGuard%20%2F%20AmneziaWG-00D4FF)](#architecture)
[![Platform](https://img.shields.io/badge/Android-API%2024%2B-3DDC84?logo=android)](#getting-started)
[![Security](https://img.shields.io/badge/Cross--App%20Isolation-FLAG__SECURE%20%2B%20Keystore-10B981)](SECURITY.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

</div>

---

## Screenshots

| VPN Shield Dashboard | Cross-App Security Settings | Spy Cam Radar | Tunnel Handshake Logs | Onboarding |
| :---: | :---: | :---: | :---: | :---: |
| <img src="docs/screenshots/01_vpn_dashboard.png" width="170" alt="VPN Dashboard" /> | <img src="docs/screenshots/03_security_settings.png" width="170" alt="Security Settings" /> | <img src="docs/screenshots/02_spy_cam_detector.png" width="170" alt="Spy Cam Detector" /> | <img src="docs/screenshots/04_tunnel_logs.png" width="170" alt="Tunnel Logs" /> | <img src="docs/screenshots/05_onboarding.png" width="170" alt="Onboarding" /> |

---

## Overview

**Secure+ Cyber Shield** combines a Cloudflare WARP WireGuard/AmneziaWG VPN tunnel with on-device RF, Wi-Fi, LAN, and egress diagnostics—built with Flutter, native Android Kotlin (`TelephonyManager`, `WifiManager`, `VpnService`), and hardware-backed key storage.

- **Handshake-Verified VPN & Custom WireGuard**: Generates Curve25519 keys on-device, registers with Cloudflare WARP (plus **WARP+ License Key** upgrades), imports **custom WireGuard `.conf` profiles**, supports **Per-App Split Tunneling** (`ExcludedApplications`), recovers automatically on Wi-Fi ↔ cellular switches, toggles via an **Android Quick Settings Tile**, triggers immediate WireGuard handshakes (`latestHandshakeEpochMillis > 0`), and fails over across UDP ports plus AmneziaWG junk-packet DPI bypass (`Jc=3, Jmin=40, Jmax=70`).
- **Real Cell Tower Radar**: Queries Android `TelephonyManager` for serving and neighboring cells (`CID`, `TAC`, `PCI`, `ARFCN`, `RSRP`, `RSRQ`, `SINR`, `Timing Advance`), resolves tower coordinates via **BeaconDB** (including multi-tower trilateration) and **OpenCellDB**, draws Timing Advance / path-loss signal rings, and rotates a live hardware-sensor compass toward the tower.
- **In-App Wi-Fi Audit, BSSID Pinning & Connect**: Audits active Wi-Fi encryption (WPA3/WPA2/WEP/Open), DNS integrity, Evil Twin APs with **Trusted Router BSSID Pinning**, and `1.1.1.1` TLS certificates—and lets you join nearby Wi-Fi networks directly from inside the app.
- **Multi-Protocol Spy Cam Radar & Trusted Whitelist**: Binds directly to Android's Wi-Fi `Network` interface (works even while VPN is active) to scan `/24` LANs for **V380 (`8899`/`5050`)**, **ICSee/XMeye (`34567`/`34569`)**, **Hikvision (`8000`/SADP `37020`)**, **Dahua (`37777`/`37810`)**, **Tapo (`2020`/`8800`)**, **Tuya (`6666`/`6668`)**, **ONVIF (`3702`)**, **SSDP (`1900`)**, **RTSP (`554`/`8554`)**, and HTTP banners, lets you whitelist **Trusted Room Devices** (`IP`/`MAC`), and includes Wi-Fi SSID/OUI detection, a live **EMF magnetometer (`µT`)**, and RSSI proximity tracking.
- **HTTPS Egress, Dual-Stack IPv6 & DNS Leak Test**: Confirms `warp=on` directly with Cloudflare Trace (`https://1.1.1.1/cdn-cgi/trace`) alongside ISP, ASN, edge datacenter (`colo`), TLS latency, real **IPv4 + IPv6 egress checks**, and **DNS resolver probes**.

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
    WS -->|"MethodChannel"| NAT["MainActivity.kt\nFLAG_SECURE • Tapjacking • Wi-Fi"]
    CT -->|"MethodChannel"| TEL["MainActivity.kt\nTelephonyManager"]
    CT -->|"HTTPS Geolocation"| BDB["BeaconDB & OpenCellDB"]
```

---

## Security & Cross-App Isolation Controls

| Control | Implementation |
| :--- | :--- |
| **Screen & Recents Privacy** | `WindowManager.LayoutParams.FLAG_SECURE` enabled by default to block third-party screen recording and Recents thumbnail leaks (toggleable in Settings). |
| **Anti-Tapjacking Overlay Guard** | `filterTouchesWhenObscured = true` applied recursively to the root view hierarchy to drop touches when another app draws an overlay. |
| **Sensitive Clipboard Guard** | Copied IPs, GPS coordinates, and logs are flagged `ClipDescription.EXTRA_IS_SENSITIVE` (Android 13+) and auto-cleared after 60 seconds. |
| **TLS-Only & System CA Pinning** | `network_security_config.xml` sets `cleartextTrafficPermitted="false"` and trusts system CAs only (blocks rogue user MITM certs). |
| **Backup & Extraction Lock** | `android:allowBackup="false"`, `backup_rules.xml`, and `data_extraction_rules.xml` exclude Keystore & preferences from cloud/ADB/D2D extraction. |
| **Config Injection Sanitization** | `WarpConfig` strips control characters/newlines and validates IPv4/IPv6/Base64 keys before rendering `wg-quick` configs. |
| **Release Hardening** | R8 code shrinking, resource shrinking, and ProGuard rules enabled in release builds (`android/app/proguard-rules.pro`). |

See [SECURITY.md](SECURITY.md) for the full security model.

---

## Project Structure

```text
lib/
├── main.dart                     # App shell, VPN dashboard, network recovery
├── vpn_controller.dart           # Handshake-verified tunnel lifecycle & QS Tile sync
├── warp_api.dart                 # Native Curve25519 keygen, WARP & WARP+ registration
├── warp_config.dart              # Sanitized wg-quick builder, .conf parser & split-tunneling
├── warp_storage.dart             # Android Keystore storage, trusted devices & BSSID pins
├── security_utils.dart           # Sensitive clipboard auto-clear & FLAG_SECURE bridge
├── wifi_security_service.dart    # Native Wi-Fi radio stats, BSSID pinning, TLS/DNS audit
├── wifi_scanner_screen.dart      # Wi-Fi Audit UI, BSSID pin toggle & Connect modal
├── cellular_tracker_screen.dart  # Real TelephonyManager map, telemetry & azimuth
├── spy_camera_detector.dart      # Multi-protocol CCTV scanner, EMF & trusted whitelist
├── network_intel_screen.dart     # HTTPS IP intelligence, IPv6 leak & DNS resolver probe
├── security_logs_screen.dart     # Live copyable WireGuard & registration logs
├── settings_screen.dart          # Cross-app isolation, split tunneling, .conf & WARP+
└── ui/cyber_theme.dart           # Shared glassmorphic Cyber UI design system
android/app/src/main/kotlin/com/warpshield/vpn/
├── MainActivity.kt               # FLAG_SECURE, TelephonyManager, Wi-Fi & app launcher queries
└── WarpTileService.kt            # Android Quick Settings Tile service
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
- `flutter test` — 15/15 unit & widget tests passing
- `flutter build apk --release` — release APK compiled (`build/app/outputs/flutter-apk/app-release.apk`)

## License

Licensed under the [MIT License](LICENSE) — Copyright (c) 2026 **Thisal Chathnuka**.

Built by [@thisal00](https://github.com/thisal00).
