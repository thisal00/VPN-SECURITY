import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Encrypted storage for the WARP identity (Android Keystore backed),
/// custom WireGuard profiles, split-tunneling exclusions, and trusted network pins.
class WarpStorage {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true, resetOnError: true),
  );

  static const _currentConfigVersion = '2';

  static const _keyVersion = 'warp_config_version';
  static const _keyPrivate = 'warp_private_key';
  static const _keyPublicSelf = 'warp_public_key';
  static const _keyPeer = 'warp_peer_public_key';
  static const _keyIpv4 = 'warp_local_ipv4';
  static const _keyIpv6 = 'warp_local_ipv6';
  static const _keyEndpoint = 'warp_endpoint';
  static const _keyDeviceId = 'warp_device_id';
  static const _keyToken = 'warp_token';
  static const _keyWarpAccountType = 'warp_account_type';
  static const _keyCustomConfig = 'custom_wg_quick_config';
  static const _keyUseCustom = 'use_custom_wg_config';

  static const _identityKeys = [
    _keyVersion,
    _keyPrivate,
    _keyPublicSelf,
    _keyPeer,
    _keyIpv4,
    _keyIpv6,
    _keyEndpoint,
    _keyDeviceId,
    _keyToken,
    _keyWarpAccountType,
  ];

  static const _keyKillSwitch = 'warp_kill_switch';
  static const _keyAutoConnectWifi = 'warp_auto_connect_wifi';
  static const _keyDnsMode = 'warp_dns_mode';
  static const _keyLastEndpoint = 'warp_last_good_endpoint';
  static const _keyExcludedApps = 'warp_excluded_apps';
  static const _keyTrustedLan = 'trusted_lan_devices';
  static const _keyPinnedBssids = 'pinned_wifi_bssids';

  static Future<bool> isRegistered() async {
    final version = await _storage.read(key: _keyVersion);
    final pk = await _storage.read(key: _keyPrivate);
    if (version != _currentConfigVersion) {
      if (pk != null) await clearKeys();
      return false;
    }
    return pk != null && pk.isNotEmpty;
  }

  static Future<void> saveKeys(Map<String, String> keys) async {
    await _storage.write(key: _keyPrivate, value: keys['private_key'] ?? '');
    await _storage.write(key: _keyPublicSelf, value: keys['public_key'] ?? '');
    await _storage.write(key: _keyPeer, value: keys['peer_public_key'] ?? '');
    await _storage.write(key: _keyIpv4, value: keys['local_ipv4'] ?? '');
    await _storage.write(key: _keyIpv6, value: keys['local_ipv6'] ?? '');
    await _storage.write(key: _keyEndpoint, value: keys['endpoint'] ?? '');
    await _storage.write(key: _keyDeviceId, value: keys['device_id'] ?? '');
    await _storage.write(key: _keyToken, value: keys['token'] ?? '');
    await _storage.write(key: _keyVersion, value: _currentConfigVersion);
  }

  static Future<Map<String, String>?> loadKeys() async {
    if (!await isRegistered()) return null;
    return {
      'private_key': await _storage.read(key: _keyPrivate) ?? '',
      'public_key': await _storage.read(key: _keyPublicSelf) ?? '',
      'peer_public_key': await _storage.read(key: _keyPeer) ?? '',
      'local_ipv4': await _storage.read(key: _keyIpv4) ?? '',
      'local_ipv6': await _storage.read(key: _keyIpv6) ?? '',
      'endpoint': await _storage.read(key: _keyEndpoint) ?? '',
      'device_id': await _storage.read(key: _keyDeviceId) ?? '',
      'token': await _storage.read(key: _keyToken) ?? '',
    };
  }

  static Future<void> clearKeys() async {
    for (final k in _identityKeys) {
      await _storage.delete(key: k);
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyLastEndpoint);
    for (final k in [_keyPrivate, _keyPeer, _keyIpv4, _keyIpv6, _keyEndpoint]) {
      await prefs.remove(k);
    }
  }

  // --------------------------------------------------- WARP+ & Custom Profile

  static Future<String> getWarpAccountType() async =>
      await _storage.read(key: _keyWarpAccountType) ?? 'WARP Free';

  static Future<void> setWarpAccountType(String type) =>
      _storage.write(key: _keyWarpAccountType, value: type);

  static Future<String?> getCustomProfile() => _storage.read(key: _keyCustomConfig);

  static Future<void> setCustomProfile(String? wgQuick) async {
    if (wgQuick == null || wgQuick.trim().isEmpty) {
      await _storage.delete(key: _keyCustomConfig);
      await _storage.write(key: _keyUseCustom, value: 'false');
    } else {
      await _storage.write(key: _keyCustomConfig, value: wgQuick);
      await _storage.write(key: _keyUseCustom, value: 'true');
    }
  }

  static Future<bool> isUsingCustomProfile() async {
    final flag = await _storage.read(key: _keyUseCustom);
    final cfg = await getCustomProfile();
    return flag == 'true' && cfg != null && cfg.trim().isNotEmpty;
  }

  // ---------------------------------------------------------- Split Tunneling

  static Future<List<String>> getExcludedApps() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_keyExcludedApps) ?? const [];
  }

  static Future<void> setExcludedApps(List<String> packages) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_keyExcludedApps, packages.toSet().toList());
  }

  // ------------------------------------------------------- Trusted Room Hosts

  static Future<Map<String, String>> getTrustedLanDevices() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyTrustedLan);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return decoded.map((k, v) => MapEntry(k, v.toString()));
    } catch (_) {
      return {};
    }
  }

  static Future<void> setTrustedLanDevice(String key, String label) async {
    final map = await getTrustedLanDevices();
    map[key] = label;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyTrustedLan, jsonEncode(map));
  }

  static Future<void> removeTrustedLanDevice(String key) async {
    final map = await getTrustedLanDevices();
    map.remove(key);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyTrustedLan, jsonEncode(map));
  }

  // ----------------------------------------------------- Evil Twin BSSID Pins

  static Future<Map<String, String>> getPinnedBssids() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyPinnedBssids);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return decoded.map((k, v) => MapEntry(k, v.toString()));
    } catch (_) {
      return {};
    }
  }

  static Future<void> pinBssid(String ssid, String bssid) async {
    final map = await getPinnedBssids();
    map[ssid] = bssid.toLowerCase();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyPinnedBssids, jsonEncode(map));
  }

  static Future<void> unpinBssid(String ssid) async {
    final map = await getPinnedBssids();
    map.remove(ssid);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyPinnedBssids, jsonEncode(map));
  }

  // ---------------------------------------------------------------- settings

  static Future<bool> getKillSwitch() async => (await _storage.read(key: _keyKillSwitch)) == 'true';
  static Future<void> setKillSwitch(bool v) => _storage.write(key: _keyKillSwitch, value: '$v');

  static Future<bool> getAutoConnectWifi() async => (await _storage.read(key: _keyAutoConnectWifi)) != 'false';
  static Future<void> setAutoConnectWifi(bool v) => _storage.write(key: _keyAutoConnectWifi, value: '$v');

  static Future<String> getDnsMode() async => await _storage.read(key: _keyDnsMode) ?? 'malware';
  static Future<void> setDnsMode(String mode) => _storage.write(key: _keyDnsMode, value: mode);

  static Future<String?> getLastGoodEndpoint() async =>
      (await SharedPreferences.getInstance()).getString(_keyLastEndpoint);
  static Future<void> setLastGoodEndpoint(String e) async =>
      (await SharedPreferences.getInstance()).setString(_keyLastEndpoint, e);

  static Future<bool> isFirstRun() async =>
      (await SharedPreferences.getInstance()).getBool('first_run_completed') != true;
  static Future<void> setFirstRun(bool isFirstRun) async =>
      (await SharedPreferences.getInstance()).setBool('first_run_completed', !isFirstRun);
}
