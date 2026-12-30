import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'warp_storage.dart';
import 'wifi_security_service.dart';

class AutoProtectionService {
  static StreamSubscription<List<ConnectivityResult>>? _subscription;
  static String? _lastCheckedSsid;

  static void startMonitoring({
    required void Function(String ssid) onUntrustedWifiDetected,
    required void Function() onNetworkChanged,
  }) {
    _subscription?.cancel();
    _subscription = Connectivity().onConnectivityChanged.listen((results) async {
      onNetworkChanged();

      if (!results.contains(ConnectivityResult.wifi)) {
        _lastCheckedSsid = null;
        return;
      }

      final autoConnect = await WarpStorage.getAutoConnectWifi();
      if (!autoConnect) return;

      final details = await WifiSecurityService.getNativeWifiDetails();
      final ssid = (details['ssid'] as String?) ?? 'Wi-Fi';
      if (ssid == _lastCheckedSsid) return;
      _lastCheckedSsid = ssid;

      final audit = await WifiSecurityService.scanCurrentNetwork();
      if (audit.isOpenNetwork || audit.threatLevel != ThreatLevel.secure) {
        onUntrustedWifiDetected(audit.ssid);
      }
    });
  }

  static void stopMonitoring() {
    _subscription?.cancel();
    _subscription = null;
  }
}
