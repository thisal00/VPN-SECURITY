import 'dart:io';

/// WARP & Custom WireGuard configuration builder.
///
/// Keys are generated on-device (real Curve25519 via native AmneziaWG) or
/// imported from a user-supplied `.conf`. Every field is sanitized before
/// rendering `wg-quick` output to prevent directive injection.
class WarpConfig {
  static const String warpPeerPublicKey = 'bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=';

  static const List<String> failoverEndpoints = [
    '162.159.192.1:2408',
    '162.159.193.1:2408',
    '162.159.195.1:2408',
    '162.159.192.1:500',
    '162.159.192.1:4500',
    '162.159.192.1:1701',
    '162.159.193.1:4500',
    '162.159.192.1:894',
    '162.159.192.1:908',
    '162.159.192.1:942',
  ];

  static const int defaultMtu = 1280;
  static const int keepAlive = 25;
  static final RegExp _b64KeyRegex = RegExp(r'^[A-Za-z0-9+/]{42,43}=$');
  static final RegExp _endpointRegex = RegExp(r'^[A-Za-z0-9.\-]+:[0-9]{1,5}$');
  static final RegExp _pkgRegex = RegExp(r'^[a-zA-Z0-9._]+$');

  final String privateKey;
  final String peerPublicKey;
  final String ipv4;
  final String ipv6;
  final String endpoint;
  final String? customDns;
  final String? customAllowedIps;
  final int mtu;
  final bool isCustom;

  const WarpConfig({
    required this.privateKey,
    required this.peerPublicKey,
    required this.ipv4,
    required this.ipv6,
    required this.endpoint,
    this.customDns,
    this.customAllowedIps,
    this.mtu = defaultMtu,
    this.isCustom = false,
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
    if (!_endpointRegex.hasMatch(s)) return failoverEndpoints.first;
    final parts = s.split(':');
    final port = int.tryParse(parts.last) ?? 0;
    if (port <= 0 || port > 65535) return '${parts.first}:2408';
    return s;
  }

  WarpConfig withEndpoint(String newEndpoint) => WarpConfig(
        privateKey: privateKey,
        peerPublicKey: peerPublicKey,
        ipv4: ipv4,
        ipv6: ipv6,
        endpoint: _cleanEndpoint(newEndpoint),
        customDns: customDns,
        customAllowedIps: customAllowedIps,
        mtu: mtu,
        isCustom: isCustom,
      );

  factory WarpConfig.fromMap(Map<String, String> keys) {
    final priv = _sanitize(keys['private_key'] ?? '');
    final pk = _sanitize(keys['peer_public_key'] ?? '');
    final rawEp = _sanitize(keys['endpoint'] ?? '');
    final ep = rawEp.isNotEmpty
        ? _cleanEndpoint(rawEp.contains(':') ? rawEp : '$rawEp:2408')
        : failoverEndpoints.first;
    return WarpConfig(
      privateKey: priv,
      peerPublicKey: pk.isNotEmpty ? pk : warpPeerPublicKey,
      ipv4: _cleanIpv4(keys['local_ipv4'] ?? ''),
      ipv6: _cleanIpv6(keys['local_ipv6'] ?? ''),
      endpoint: ep,
    );
  }

  /// Parses a user-imported WireGuard `.conf` text safely into a [WarpConfig].
  /// Throws a [FormatException] if required keys or endpoint are missing/invalid.
  factory WarpConfig.parseWgQuick(String raw) {
    String priv = '';
    String pub = '';
    String addrV4 = '';
    String addrV6 = '';
    String dns = '';
    String allowed = '';
    String ep = '';
    int mtu = defaultMtu;

    String section = '';
    for (final rawLine in raw.split('\n')) {
      final line = rawLine.split('#').first.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('[') && line.endsWith(']')) {
        section = line.substring(1, line.length - 1).trim().toLowerCase();
        continue;
      }
      final idx = line.indexOf('=');
      if (idx <= 0) continue;
      final key = line.substring(0, idx).trim().toLowerCase();
      final val = _sanitize(line.substring(idx + 1));
      if (section == 'interface') {
        if (key == 'privatekey') priv = val;
        if (key == 'address') {
          for (final part in val.split(',')) {
            final ip = part.trim().split('/').first;
            final parsed = InternetAddress.tryParse(ip);
            if (parsed?.type == InternetAddressType.IPv4) addrV4 = parsed!.address;
            if (parsed?.type == InternetAddressType.IPv6) addrV6 = parsed!.address;
          }
        }
        if (key == 'dns') dns = val;
        if (key == 'mtu') mtu = (int.tryParse(val) ?? defaultMtu).clamp(576, 1500);
      } else if (section == 'peer') {
        if (key == 'publickey') pub = val;
        if (key == 'endpoint') ep = val;
        if (key == 'allowedips') allowed = val;
      }
    }

    if (!_b64KeyRegex.hasMatch(priv)) {
      throw const FormatException('Missing or invalid [Interface] PrivateKey');
    }
    if (!_b64KeyRegex.hasMatch(pub)) {
      throw const FormatException('Missing or invalid [Peer] PublicKey');
    }
    if (!_endpointRegex.hasMatch(ep)) {
      throw const FormatException('Missing or invalid [Peer] Endpoint (host:port)');
    }
    if (addrV4.isEmpty) {
      throw const FormatException('Missing valid IPv4 [Interface] Address');
    }

    return WarpConfig(
      privateKey: priv,
      peerPublicKey: pub,
      ipv4: addrV4,
      ipv6: addrV6,
      endpoint: _cleanEndpoint(ep),
      customDns: dns.isNotEmpty ? dns : null,
      customAllowedIps: allowed.isNotEmpty ? allowed : null,
      mtu: mtu,
      isCustom: true,
    );
  }

  bool get isValid =>
      _b64KeyRegex.hasMatch(privateKey) &&
      _b64KeyRegex.hasMatch(peerPublicKey) &&
      _endpointRegex.hasMatch(endpoint);

  String get endpointHost => endpoint.split(':').first;

  static List<String> dnsServers(String mode, {bool includeV6 = false}) {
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

  /// Generates a sanitized wg-quick config with optional split-tunnel exclusions.
  String generateWgQuickConfig({
    String dnsMode = 'malware',
    bool includeV6 = false,
    bool dpiBypass = false,
    List<String> excludedApps = const [],
  }) {
    final useV6 = includeV6 && ipv6.isNotEmpty;
    final address = useV6 ? '$ipv4/32, $ipv6/128' : '$ipv4/32';
    final allowed = customAllowedIps ?? (useV6 ? '0.0.0.0/0, ::/0' : '0.0.0.0/0');
    final dns = customDns ?? dnsServers(dnsMode, includeV6: useV6).join(', ');
    final awgJunk = dpiBypass ? '\nJc = 3\nJmin = 40\nJmax = 70' : '';

    final cleanExcluded = excludedApps.where((p) => _pkgRegex.hasMatch(p)).toSet().toList();
    final exclLine = cleanExcluded.isNotEmpty ? '\nExcludedApplications = ${cleanExcluded.join(', ')}' : '';

    return '''[Interface]
PrivateKey = $privateKey
Address = $address
DNS = $dns
MTU = $mtu$exclLine$awgJunk

[Peer]
PublicKey = $peerPublicKey
AllowedIPs = $allowed
Endpoint = $endpoint
PersistentKeepalive = $keepAlive''';
  }
}
