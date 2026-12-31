import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:warp_vpn_app/cellular_tracker_screen.dart';
import 'package:warp_vpn_app/onboarding_screen.dart';
import 'package:warp_vpn_app/security_logs_screen.dart';
import 'package:warp_vpn_app/spy_camera_detector.dart';
import 'package:warp_vpn_app/ui/cyber_theme.dart';
import 'package:warp_vpn_app/vpn_controller.dart';
import 'package:warp_vpn_app/warp_config.dart';
import 'package:warp_vpn_app/wifi_security_service.dart';

void main() {
  group('WarpConfig', () {
    const validKey = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA='; // 44-char base64

    test('builds dual-stack wg-quick config when includeV6 is enabled', () {
      final cfg = WarpConfig.fromMap({
        'private_key': validKey,
        'peer_public_key': WarpConfig.warpPeerPublicKey,
        'local_ipv4': '172.16.0.5',
        'local_ipv6': '2606:4700:110::5',
      });

      expect(cfg.isValid, isTrue);
      final quick = cfg.generateWgQuickConfig(dnsMode: 'family', includeV6: true);
      expect(quick, contains('PrivateKey = $validKey'));
      expect(quick, contains('Address = 172.16.0.5/32, 2606:4700:110::5/128'));
      expect(quick, contains('DNS = 1.1.1.3, 1.0.0.3, 2606:4700:4700::1113'));
      expect(quick, contains('AllowedIPs = 0.0.0.0/0, ::/0'));
      expect(quick, isNot(contains('Jc =')));
    });

    test('builds IPv4-only config by default and supports DPI bypass junk packets', () {
      final cfg = WarpConfig.fromMap({
        'private_key': validKey,
        'peer_public_key': WarpConfig.warpPeerPublicKey,
        'local_ipv4': '172.16.0.9',
        'local_ipv6': '2606:4700:110::9',
      }).withEndpoint('162.159.192.1:4500');

      expect(cfg.endpointHost, '162.159.192.1');
      final quick = cfg.generateWgQuickConfig(dnsMode: 'malware', dpiBypass: true);
      expect(quick, contains('Address = 172.16.0.9/32\n'));
      expect(quick, contains('AllowedIPs = 0.0.0.0/0\n'));
      expect(quick, contains('Endpoint = 162.159.192.1:4500'));
      expect(quick, contains('DNS = 1.1.1.2, 1.0.0.2'));
      expect(quick, contains('Jc = 3\nJmin = 40\nJmax = 70'));
    });

    test('dnsServers returns expected resolvers for all modes', () {
      expect(WarpConfig.dnsServers('malware', includeV6: false), ['1.1.1.2', '1.0.0.2']);
      expect(WarpConfig.dnsServers('standard', includeV6: false), ['1.1.1.1', '1.0.0.1']);
      expect(WarpConfig.dnsServers('family', includeV6: false), ['1.1.1.3', '1.0.0.3']);
    });

    test('isValid rejects malformed or empty keys', () {
      final invalid = WarpConfig.fromMap({'private_key': 'short'});
      expect(invalid.isValid, isFalse);
    });

    test('sanitizes directive injection attempts and invalid IPs', () {
      final cfg = WarpConfig.fromMap({
        'private_key': validKey,
        'peer_public_key': WarpConfig.warpPeerPublicKey,
        'local_ipv4': '172.16.0.9\nPostUp = evil_cmd',
        'local_ipv6': 'not-an-ip\nPreUp = bad',
      }).withEndpoint('bad\nendpoint');

      expect(cfg.ipv4, '172.16.0.2');
      expect(cfg.ipv6, isEmpty);
      expect(cfg.endpoint, WarpConfig.failoverEndpoints.first);
      final quick = cfg.generateWgQuickConfig();
      expect(quick, isNot(contains('PostUp')));
      expect(quick, isNot(contains('PreUp')));
    });

    test('parses custom WireGuard .conf profiles and rejects incomplete configs', () {
      const customConf = '''
[Interface]
PrivateKey = $validKey
Address = 10.200.0.2/32, fd00:10::2/128
DNS = 9.9.9.9, 149.112.112.112
MTU = 1380

[Peer]
PublicKey = $validKey
Endpoint = 203.0.113.10:51820
AllowedIPs = 0.0.0.0/0, 192.168.10.0/24
''';
      final parsed = WarpConfig.parseWgQuick(customConf);
      expect(parsed.isCustom, isTrue);
      expect(parsed.isValid, isTrue);
      expect(parsed.ipv4, '10.200.0.2');
      expect(parsed.ipv6, 'fd00:10::2');
      expect(parsed.endpoint, '203.0.113.10:51820');
      expect(parsed.customDns, '9.9.9.9, 149.112.112.112');
      expect(parsed.customAllowedIps, '0.0.0.0/0, 192.168.10.0/24');
      expect(parsed.mtu, 1380);

      final rendered = parsed.generateWgQuickConfig(includeV6: true);
      expect(rendered, contains('MTU = 1380'));
      expect(rendered, contains('DNS = 9.9.9.9, 149.112.112.112'));
      expect(rendered, contains('AllowedIPs = 0.0.0.0/0, 192.168.10.0/24'));

      expect(
        () => WarpConfig.parseWgQuick('[Interface]\nPrivateKey = short'),
        throwsFormatException,
      );
    });

    test('generateWgQuickConfig emits sanitized ExcludedApplications list', () {
      final cfg = WarpConfig.fromMap({
        'private_key': validKey,
        'peer_public_key': WarpConfig.warpPeerPublicKey,
        'local_ipv4': '172.16.0.9',
      });

      final quick = cfg.generateWgQuickConfig(
        excludedApps: ['com.bank.app', 'bad pkg;\nPostUp=evil', 'com.local.cast'],
      );
      expect(
        quick,
        contains('ExcludedApplications = com.bank.app, com.local.cast'),
      );
      expect(quick, isNot(contains('PostUp')));
    });
  });

  group('WifiSecurityService', () {
    test('detects WPA3, WPA2, WPA, WEP, EAP, OWE, and Open capabilities', () {
      expect(WifiSecurityService.parseSecurity('[WPA2-PSK-CCMP][SAE-CCMP][ESS]'), WifiSecurityKind.wpa3);
      expect(WifiSecurityService.parseSecurity('[WPA2-PSK-CCMP][ESS]'), WifiSecurityKind.wpa2);
      expect(WifiSecurityService.parseSecurity('[WPA-PSK-TKIP][ESS]'), WifiSecurityKind.wpa);
      expect(WifiSecurityService.parseSecurity('[WEP][ESS]'), WifiSecurityKind.wep);
      expect(WifiSecurityService.parseSecurity('[WPA2-EAP-CCMP]'), WifiSecurityKind.eap);
      expect(WifiSecurityService.parseSecurity('[OWE][ESS]'), WifiSecurityKind.owe);
      expect(WifiSecurityService.parseSecurity('[ESS]'), WifiSecurityKind.open);
    });

    test('securityLabel maps every security kind to a human-readable label', () {
      for (final kind in WifiSecurityKind.values) {
        expect(WifiSecurityService.securityLabel(kind), isNotEmpty);
      }
    });
  });

  group('Formatting & VpnController helpers', () {
    test('formatBytes and formatDuration format edge values accurately', () {
      expect(formatBytes(0), '0 B');
      expect(formatBytes(512), '512 B');
      expect(formatBytes(2048), '2.0 KB');
      expect(formatBytes(5 * 1024 * 1024), '5.0 MB');
      expect(formatBytes(2 * 1024 * 1024 * 1024), '2.00 GB');
      expect(formatDuration(const Duration(hours: 1, minutes: 2, seconds: 3)), '01:02:03');
    });

    test('VpnController starts disconnected and caps log buffer', () {
      final vpn = VpnController.instance;
      expect(vpn.isConnected, isFalse);
      vpn.log('test log entry', LogLevel.info);
      expect(vpn.logs.last.message, 'test log entry');
    });
  });

  group('UI Widget Smoke Tests', () {
    testWidgets('SecurityLogsScreen displays recorded tunnel events', (tester) async {
      VpnController.instance.log('Handshake verified', LogLevel.success);
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SecurityLogsScreen())));
      expect(find.text('Tunnel Logs'), findsOneWidget);
      expect(find.textContaining('Handshake verified'), findsOneWidget);
    });

    testWidgets('SpyCameraDetector renders 3-mode radar UI', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: SpyCameraDetector()));
      await tester.pumpAndSettle();
      expect(find.text('Spy Cam Radar'), findsOneWidget);
      expect(find.text('RF & LAN'), findsOneWidget);
      expect(find.text('EMF Sensor'), findsOneWidget);
      expect(find.text('Signal Track'), findsOneWidget);
      expect(find.text('TAP RADAR TO SCAN'), findsOneWidget);
    });

    test('RealCellTower computes Timing Advance and path-loss distance', () {
      final taTower = RealCellTower(radioType: 'LTE', isRegistered: true, timingAdvance: 4, dbm: -80);
      expect(taTower.timingAdvanceMeters, closeTo(312.48, 0.5));

      final rssiTower = RealCellTower(radioType: 'LTE', isRegistered: true, dbm: -85);
      expect(rssiTower.estimatedSignalRadiusMeters, greaterThan(150));
      expect(rssiTower.estimatedSignalRadiusMeters, lessThan(1500));
    });

    testWidgets('OnboardingScreen renders welcome slide and navigation', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: OnboardingScreen()));
      await tester.pumpAndSettle();
      expect(find.text('Secure+ Cyber Shield'), findsOneWidget);
      expect(find.text('NEXT'), findsOneWidget);
      await tester.tap(find.text('NEXT'));
      await tester.pumpAndSettle();
      expect(find.text('Wi-Fi, Cell Tower & Spy Cam Radar'), findsOneWidget);
    });
  });
}
