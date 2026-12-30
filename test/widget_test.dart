import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:warp_vpn_app/security_logs_screen.dart';
import 'package:warp_vpn_app/ui/cyber_theme.dart';
import 'package:warp_vpn_app/warp_config.dart';
import 'package:warp_vpn_app/wifi_security_service.dart';

void main() {
  group('WarpConfig', () {
    test('builds valid wg-quick config with selected DNS mode', () {
      const dummyKey = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA='; // 44 chars
      final cfg = WarpConfig.fromMap({
        'private_key': dummyKey,
        'peer_public_key': WarpConfig.warpPeerPublicKey,
        'local_ipv4': '172.16.0.5',
        'local_ipv6': '2606:4700:110::5',
      });

      expect(cfg.isValid, isTrue);
      final quick = cfg.generateWgQuickConfig(dnsMode: 'family');
      expect(quick, contains('PrivateKey = $dummyKey'));
      expect(quick, contains('Address = 172.16.0.5/32, 2606:4700:110::5/128'));
      expect(quick, contains('DNS = 1.1.1.3, 1.0.0.3'));
      expect(quick, contains('AllowedIPs = 0.0.0.0/0, ::/0'));
    });

    test('dnsServers covers all modes', () {
      expect(WarpConfig.dnsServers('malware', includeV6: false), ['1.1.1.2', '1.0.0.2']);
      expect(WarpConfig.dnsServers('standard', includeV6: false), ['1.1.1.1', '1.0.0.1']);
      expect(WarpConfig.dnsServers('family', includeV6: false), ['1.1.1.3', '1.0.0.3']);
    });
  });

  group('WifiSecurityService.parseSecurity', () {
    test('detects WPA3, WPA2, WEP, EAP, and Open capabilities', () {
      expect(WifiSecurityService.parseSecurity('[WPA2-PSK-CCMP][SAE-CCMP][ESS]'), WifiSecurityKind.wpa3);
      expect(WifiSecurityService.parseSecurity('[WPA2-PSK-CCMP][ESS]'), WifiSecurityKind.wpa2);
      expect(WifiSecurityService.parseSecurity('[WPA-PSK-TKIP][ESS]'), WifiSecurityKind.wpa);
      expect(WifiSecurityService.parseSecurity('[WEP][ESS]'), WifiSecurityKind.wep);
      expect(WifiSecurityService.parseSecurity('[WPA2-EAP-CCMP]'), WifiSecurityKind.eap);
      expect(WifiSecurityService.parseSecurity('[ESS]'), WifiSecurityKind.open);
    });
  });

  group('Formatting helpers', () {
    test('formatBytes and formatDuration format accurately', () {
      expect(formatBytes(0), '0 B');
      expect(formatBytes(2048), '2.0 KB');
      expect(formatBytes(5 * 1024 * 1024), '5.0 MB');
      expect(formatDuration(const Duration(hours: 1, minutes: 2, seconds: 3)), '01:02:03');
    });
  });

  testWidgets('SecurityLogsScreen renders empty state cleanly', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SecurityLogsScreen())));
    expect(find.text('Tunnel Logs'), findsOneWidget);
    expect(find.text('No tunnel events recorded yet.'), findsOneWidget);
  });
}
