import 'dart:io';

/// WARP WireGuard configuration builder.
///
/// Keys are always generated on-device (real Curve25519 via the native
/// AmneziaWG crypto) and registered with Cloudflare. Every field is sanitized
/// before generating wg-quick configs to prevent directive injection.
class WarpConfig {
  /// Cloudflare WARP peer public key (identical for every WARP account).
  static const String warpPeerPublicKey = 'bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=';

  /// Anycast WARP endpoints. Several UDP ports are tried because some ISPs /
  /// mobile carriers block 2408.
  static const List<String> failoverEndpoints = [
    '162.159.192.1:2408',
    '162.159.193.1:2408',
    '162.159.195.1:2408',
    '162.159.192.1:500',
    '162.159.192.1:1701',
    '162.159.192.1:4500',
    '162.159.193.1:4500',
    '162.159.192.1:894',
  ];

  static const int mtu = 1280;
  static const int keepAlive = 25;
  static final RegExp _b64KeyRegex = RegExp(r'^[A-Za-z0-9+/]{42,43}=$');
  static final RegExp _endpointRegex = RegExp(r'^[A-Za-z0-9.\-]+:[0-9]{1,5}$');

  final String privateKey;
  final String peerPublicKey;
  final String ipv4;
  final String ipv6;
  final String endpoint;

  const WarpConfig({
    required this.privateKey,
    required this.peerPublicKey,
    required this.ipv4,
    required this.ipv6,
    required this.endpoint,
  });

  static String _sanitize(String raw) =>
      raw.replaceAll(RegExp(r'[\r\n\x00\[\]#;]'), '').trim();

  static String _cleanIpv4(String raw) {
    final s = _sanitize(raw).split('/').first;
    final parsed = InternetAddress.tryParse(s);
    if (parsed != null && parsed.type == InternetAddressType.IPv4) return parsed.address;
    return '172.16.0.2';
  }

  static String _cleanIpv6(String raw) {
    final s = _sanitize(raw).split('/').first;
    if (s.isEmpty) return '';
    final parsed = InternetAddress.tryParse(s);
    if (parsed != null && parsed.type == InternetAddressType.IPv6) return parsed.address;
    return '';
  }

  static String _cleanEndpoint(String raw) {
    final s = _sanitize(raw);
    return _endpointRegex.hasMatch(s) ? s : failoverEndpoints.first;
  }

  WarpConfig withEndpoint(String newEndpoint) => WarpConfig(
        privateKey: privateKey,
        peerPublicKey: peerPublicKey,
        ipv4: ipv4,
        ipv6: ipv6,
        endpoint: _cleanEndpoint(newEndpoint),
      );

  factory WarpConfig.fromMap(Map<String, String> keys) {
    final priv = _sanitize(keys['private_key'] ?? '');
    final pk = _sanitize(keys['peer_public_key'] ?? '');
    return WarpConfig(
      privateKey: priv,
      peerPublicKey: pk.isNotEmpty ? pk : warpPeerPublicKey,
      ipv4: _cleanIpv4(keys['local_ipv4'] ?? ''),
      ipv6: _cleanIpv6(keys['local_ipv6'] ?? ''),
      endpoint: failoverEndpoints.first,
    );
  }

  bool get isValid =>
      _b64KeyRegex.hasMatch(privateKey) &&
      _b64KeyRegex.hasMatch(peerPublicKey) &&
      _endpointRegex.hasMatch(endpoint);

  String get endpointHost => endpoint.split(':').first;

  /// Cloudflare resolvers for each DNS mode chosen in Settings.
  static List<String> dnsServers(String mode, {bool includeV6 = true}) {
    switch (mode) {
      case 'family':
        return ['1.1.1.3', '1.0.0.3', if (includeV6) ...['2606:4700:4700::1113', '2606:4700:4700::1003']];
      case 'standard':
        return ['1.1.1.1', '1.0.0.1', if (includeV6) ...['2606:4700:4700::1111', '2606:4700:4700::1001']];
      case 'malware':
      default:
        return ['1.1.1.2', '1.0.0.2', if (includeV6) ...['2606:4700:4700::1112', '2606:4700:4700::1002']];
    }
  }

  /// wg-quick config. Jc/S/H values are the "no obfuscation" AmneziaWG
  /// defaults, which makes the tunnel wire-compatible with plain WireGuard
  /// (required by Cloudflare WARP).
  String generateWgQuickConfig({String dnsMode = 'malware'}) {
    final hasV6 = ipv6.isNotEmpty;
    final address = hasV6 ? '$ipv4/32, $ipv6/128' : '$ipv4/32';
    final allowed = hasV6 ? '0.0.0.0/0, ::/0' : '0.0.0.0/0';
    final dns = dnsServers(dnsMode, includeV6: hasV6).join(', ');
    return '''[Interface]
PrivateKey = $privateKey
Address = $address
DNS = $dns
MTU = $mtu
Jc = 0
Jmin = 0
Jmax = 0
S1 = 0
S2 = 0
H1 = 1
H2 = 2
H3 = 3
H4 = 4

[Peer]
PublicKey = $peerPublicKey
AllowedIPs = $allowed
Endpoint = $endpoint
PersistentKeepalive = $keepAlive''';
  }
}
