import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/services.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:wifi_scan/wifi_scan.dart';

import 'warp_storage.dart';

enum ThreatLevel { secure, moderate, dangerous, unknown }

enum WifiSecurityKind { wpa3, wpa2, wpa, wep, eap, owe, open }

class WifiScanResult {
  final bool isWifi;
  final String ssid;
  final String bssid;
  final String ipAddress;
  final String gatewayIp;
  final String encryptionType;
  final int? rssi;
  final int? linkSpeedMbps;
  final int? frequencyMhz;
  final String? wifiStandard;
  final bool isDnsHijacked;
  final bool isSslStripped;
  final bool isRogueAp;
  final bool isOpenNetwork;
  final bool isBssidPinned;
  final String? pinnedBssid;
  final int securityScore;
  final ThreatLevel threatLevel;
  final List<String> issues;

  WifiScanResult({
    required this.isWifi,
    required this.ssid,
    required this.bssid,
    required this.ipAddress,
    required this.gatewayIp,
    required this.encryptionType,
    this.rssi,
    this.linkSpeedMbps,
    this.frequencyMhz,
    this.wifiStandard,
    required this.isDnsHijacked,
    required this.isSslStripped,
    required this.isRogueAp,
    required this.isOpenNetwork,
    this.isBssidPinned = false,
    this.pinnedBssid,
    required this.securityScore,
    required this.threatLevel,
    required this.issues,
  });

  String? get bandLabel {
    final f = frequencyMhz;
    if (f == null) return null;
    if (f >= 5925) return '6 GHz';
    if (f >= 4900) return '5 GHz';
    return '2.4 GHz';
  }
}

class WifiSecurityService {
  static final NetworkInfo _networkInfo = NetworkInfo();
  static const _native = MethodChannel('com.warpshield.vpn/native');

  static WifiSecurityKind parseSecurity(String capabilities) {
    final c = capabilities.toUpperCase();
    if (c.contains('EAP')) return WifiSecurityKind.eap;
    if (c.contains('SAE') || c.contains('WPA3')) return WifiSecurityKind.wpa3;
    if (c.contains('OWE')) return WifiSecurityKind.owe;
    if (c.contains('WPA2') || c.contains('RSN')) return WifiSecurityKind.wpa2;
    if (c.contains('WPA')) return WifiSecurityKind.wpa;
    if (c.contains('WEP')) return WifiSecurityKind.wep;
    return WifiSecurityKind.open;
  }

  static String securityLabel(WifiSecurityKind kind) {
    return switch (kind) {
      WifiSecurityKind.wpa3 => 'WPA3',
      WifiSecurityKind.wpa2 => 'WPA2',
      WifiSecurityKind.wpa => 'WPA',
      WifiSecurityKind.wep => 'WEP (Weak)',
      WifiSecurityKind.eap => 'WPA-Enterprise',
      WifiSecurityKind.owe => 'Enhanced Open',
      WifiSecurityKind.open => 'Open (Unsecured)',
    };
  }

  static Future<String> connectToWifi({
    required String ssid,
    String password = '',
    required WifiSecurityKind security,
  }) async {
    final secArg = switch (security) {
      WifiSecurityKind.wpa3 => 'wpa3',
      WifiSecurityKind.wpa2 => 'wpa2',
      WifiSecurityKind.wpa => 'wpa',
      WifiSecurityKind.wep => 'wep',
      WifiSecurityKind.eap => 'eap',
      WifiSecurityKind.owe => 'owe',
      WifiSecurityKind.open => 'open',
    };
    final res = await _native.invokeMethod<String>('connectWifi', {
      'ssid': ssid,
      'password': password,
      'security': secArg,
    });
    return res ?? 'unknown';
  }

  static Future<void> openWifiSettings() async {
    try {
      await _native.invokeMethod('openWifiSettings');
    } catch (_) {}
  }

  static Future<Map<String, dynamic>> getNativeWifiDetails() async {
    try {
      return await _native.invokeMapMethod<String, dynamic>('getWifiDetails') ?? const {};
    } catch (_) {
      return const {};
    }
  }

  static Future<List<WiFiAccessPoint>> scanSurroundingNetworks() async {
    try {
      final canStart = await WiFiScan.instance.canStartScan();
      if (canStart == CanStartScan.yes) {
        await WiFiScan.instance.startScan();
        await Future.delayed(const Duration(milliseconds: 1400));
      }
      final canGet = await WiFiScan.instance.canGetScannedResults();
      if (canGet == CanGetScannedResults.yes) {
        final raw = await WiFiScan.instance.getScannedResults();
        // Keep strongest entry per (ssid, bssid) and sort strongest first
        final seen = <String, WiFiAccessPoint>{};
        for (final ap in raw) {
          final key = '${ap.ssid}|${ap.bssid}';
          final existing = seen[key];
          if (existing == null || ap.level > existing.level) {
            seen[key] = ap;
          }
        }
        final list = seen.values.toList()..sort((a, b) => b.level.compareTo(a.level));
        return list;
      }
    } catch (_) {}
    return [];
  }

  /// Audits the active network using real radio, DNS, and TLS checks.
  static Future<WifiScanResult> scanCurrentNetwork({List<WiFiAccessPoint>? scannedAps}) async {
    final connectivityResult = await Connectivity().checkConnectivity();
    final isWifi = connectivityResult.contains(ConnectivityResult.wifi);
    final isVpn = connectivityResult.contains(ConnectivityResult.vpn);

    if (!isWifi) {
      return WifiScanResult(
        isWifi: false,
        ssid: isVpn ? 'Cellular + WARP Tunnel' : 'Cellular Mobile Data',
        bssid: 'Carrier Radio',
        ipAddress: 'Dynamic Carrier IP',
        gatewayIp: 'Carrier Gateway',
        encryptionType: isVpn ? 'WireGuard + LTE/5G' : 'LTE / 5G Radio',
        isDnsHijacked: false,
        isSslStripped: false,
        isRogueAp: false,
        isOpenNetwork: false,
        securityScore: isVpn ? 98 : 86,
        threatLevel: ThreatLevel.secure,
        issues: isVpn
            ? const []
            : const ['Carrier can observe unencrypted DNS unless Secure+ VPN is active'],
      );
    }

    final nativeDetails = await getNativeWifiDetails();
    String ssid = (nativeDetails['ssid'] as String?) ?? '';
    String bssid = (nativeDetails['bssid'] as String?) ?? '';
    String ip = '';
    String gateway = '';

    try {
      if (ssid.isEmpty) {
        final fetchedSsid = await _networkInfo.getWifiName();
        if (fetchedSsid != null && fetchedSsid.isNotEmpty) {
          ssid = fetchedSsid.replaceAll('"', '');
        }
      }
      if (bssid.isEmpty) bssid = await _networkInfo.getWifiBSSID() ?? '';
      ip = await _networkInfo.getWifiIP() ?? '';
      gateway = await _networkInfo.getWifiGatewayIP() ?? '';
    } catch (_) {}

    if (ssid.isEmpty || ssid == '<unknown ssid>') ssid = 'Connected Wi-Fi';
    if (bssid.isEmpty) bssid = 'Unavailable';
    if (ip.isEmpty) ip = 'Unavailable';
    if (gateway.isEmpty) gateway = 'Unavailable';

    final int? rssi = (nativeDetails['rssi'] as num?)?.toInt();
    final int? linkSpeed = (nativeDetails['linkSpeedMbps'] as num?)?.toInt();
    final int? freq = (nativeDetails['frequencyMhz'] as num?)?.toInt();
    final String? standard = nativeDetails['wifiStandard'] as String?;

    final List<String> issues = [];
    int score = 100;
    bool isDnsHijacked = false;
    bool isSslStripped = false;
    bool isRogueAp = false;
    bool isOpen = false;
    String encryption = 'WPA2 / WPA3';

    // 1. Check real encryption from surrounding AP scan if available
    final matchingAp = scannedAps?.where((ap) {
      if (bssid != 'Unavailable' && ap.bssid.toLowerCase() == bssid.toLowerCase()) return true;
      return ap.ssid.isNotEmpty && ap.ssid == ssid;
    }).firstOrNull;

    if (matchingAp != null) {
      final kind = parseSecurity(matchingAp.capabilities);
      encryption = securityLabel(kind);
      if (kind == WifiSecurityKind.open) {
        isOpen = true;
        score -= 35;
        issues.add('Open Wi-Fi network without wireless encryption — enable VPN Shield.');
      } else if (kind == WifiSecurityKind.wep) {
        isOpen = true;
        score -= 35;
        issues.add('Legacy WEP encryption is trivially crackable — enable VPN Shield.');
      }
    } else {
      final lower = ssid.toLowerCase();
      if (lower.contains('free') ||
          lower.contains('public') ||
          lower.contains('guest') ||
          lower.contains('airport')) {
        encryption = 'Likely Public Hotspot';
        score -= 20;
        issues.add('Public/guest hotspot name detected — verify encryption and keep VPN active.');
      }
    }

    // 2. Real DNS resolution test
    try {
      final lookup = await InternetAddress.lookup('cloudflare.com').timeout(const Duration(seconds: 3));
      if (lookup.isEmpty) {
        isDnsHijacked = true;
        score -= 25;
        issues.add('DNS resolution returned empty records.');
      }
    } catch (_) {
      isDnsHijacked = true;
      score -= 20;
      issues.add('DNS lookup failed or timed out on this gateway.');
    }

    // 3. Duplicate-SSID / Pinned BSSID Evil Twin check
    final pinnedMap = await WarpStorage.getPinnedBssids();
    final pinned = pinnedMap[ssid];
    final isPinned = pinned != null && pinned.isNotEmpty;
    if (isPinned && bssid != 'Unavailable' && bssid.toLowerCase() != pinned.toLowerCase()) {
      isRogueAp = true;
      score -= 40;
      issues.add('EVIL TWIN ALERT: "$ssid" is pinned to BSSID $pinned, but connected to $bssid.');
    } else if (bssid == '00:00:00:00:00:00' || bssid.toLowerCase().startsWith('ff:ff')) {
      isRogueAp = true;
      score -= 25;
      issues.add('Suspicious/zeroed gateway BSSID detected.');
    } else if (scannedAps != null && ssid != 'Connected Wi-Fi') {
      final sameSsidOpen = scannedAps.any(
        (ap) =>
            ap.ssid == ssid &&
            ap.bssid.toLowerCase() != bssid.toLowerCase() &&
            parseSecurity(ap.capabilities) == WifiSecurityKind.open,
      );
      if (sameSsidOpen) {
        isRogueAp = true;
        score -= 30;
        issues.add('Another unencrypted AP is broadcasting the exact same SSID "$ssid" (Evil Twin risk).');
      }
    }

    // 4. Real TLS certificate check against 1.1.1.1:443
    try {
      final socket = await SecureSocket.connect(
        '1.1.1.1',
        443,
        timeout: const Duration(seconds: 3),
        onBadCertificate: (_) {
          isSslStripped = true;
          return false;
        },
      );
      socket.destroy();
    } catch (e) {
      if (isSslStripped || e.toString().toLowerCase().contains('certificate')) {
        isSslStripped = true;
        score -= 35;
        issues.add('TLS certificate mismatch detected — possible captive portal or MITM proxy.');
      }
    }

    score = score.clamp(10, 100);
    final level = score >= 80
        ? ThreatLevel.secure
        : (score >= 50 ? ThreatLevel.moderate : ThreatLevel.dangerous);

    return WifiScanResult(
      isWifi: true,
      ssid: ssid,
      bssid: bssid,
      ipAddress: ip,
      gatewayIp: gateway,
      encryptionType: encryption,
      rssi: rssi,
      linkSpeedMbps: linkSpeed,
      frequencyMhz: freq,
      wifiStandard: standard,
      isDnsHijacked: isDnsHijacked,
      isSslStripped: isSslStripped,
      isRogueAp: isRogueAp,
      isOpenNetwork: isOpen,
      isBssidPinned: isPinned,
      pinnedBssid: pinned,
      securityScore: score,
      threatLevel: level,
      issues: issues,
    );
  }
}
