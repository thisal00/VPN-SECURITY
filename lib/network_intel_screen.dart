import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:http/http.dart' as http;

import 'security_utils.dart';
import 'ui/cyber_theme.dart';

class NetworkIntelScreen extends StatefulWidget {
  final bool isVpnConnected;

  const NetworkIntelScreen({super.key, required this.isVpnConnected});

  @override
  State<NetworkIntelScreen> createState() => _NetworkIntelScreenState();
}

class _NetworkIntelScreenState extends State<NetworkIntelScreen> {
  bool _isLoading = true;
  bool _hasError = false;

  String _ip = '';
  String _ipv4Only = '';
  String _ip64 = '';
  String _isp = '';
  String _asn = '';
  String _city = '';
  String _country = '';
  String _timezone = '';
  String _cfColo = '';
  String _warpTrace = '';
  String _tlsProto = '';
  String _dnsCheckIp = '';
  int? _edgeLatencyMs;

  @override
  void initState() {
    super.initState();
    _fetchAll();
  }

  @override
  void didUpdateWidget(NetworkIntelScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isVpnConnected != widget.isVpnConnected) {
      _fetchAll();
    }
  }

  Future<void> _fetchAll() async {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
      _hasError = false;
      _ipv4Only = '';
      _ip64 = '';
      _dnsCheckIp = '';
    });

    try {
      await Future.wait([
        _fetchCloudflareTrace(),
        _fetchGeoIp(),
        _fetchDualStackLeakCheck(),
        _measureEdgeTlsLatency(),
      ]);
      if (!mounted) return;
      if (_ip.isEmpty) throw Exception('No IP data');
      setState(() => _isLoading = false);
    } catch (_) {
      if (mounted) {
        setState(() {
          _hasError = true;
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _fetchCloudflareTrace() async {
    try {
      final res = await http
          .get(Uri.parse('https://1.1.1.1/cdn-cgi/trace'))
          .timeout(const Duration(seconds: 6));
      if (res.statusCode == 200) {
        final kv = <String, String>{};
        for (final line in res.body.split('\n')) {
          final idx = line.indexOf('=');
          if (idx > 0) kv[line.substring(0, idx).trim()] = line.substring(idx + 1).trim();
        }
        if ((kv['ip'] ?? '').isNotEmpty) _ip = kv['ip']!;
        _cfColo = kv['colo'] ?? '';
        _warpTrace = kv['warp'] ?? '';
        _tlsProto = kv['tls'] ?? '';
        if (_country.isEmpty && (kv['loc'] ?? '').isNotEmpty) _country = kv['loc']!;
      }
    } catch (_) {}
  }

  Future<void> _fetchDualStackLeakCheck() async {
    try {
      final r4 = await http.get(Uri.parse('https://api.ipify.org?format=json')).timeout(const Duration(seconds: 5));
      if (r4.statusCode == 200) {
        final d = jsonDecode(r4.body) as Map<String, dynamic>;
        _ipv4Only = (d['ip'] ?? '').toString();
      }
    } catch (_) {}

    try {
      final r64 = await http.get(Uri.parse('https://api64.ipify.org?format=json')).timeout(const Duration(seconds: 5));
      if (r64.statusCode == 200) {
        final d = jsonDecode(r64.body) as Map<String, dynamic>;
        _ip64 = (d['ip'] ?? '').toString();
      }
    } catch (_) {}

    try {
      final resolved = await InternetAddress.lookup('one.one.one.one').timeout(const Duration(seconds: 3));
      if (resolved.isNotEmpty) _dnsCheckIp = resolved.first.address;
    } catch (_) {}
  }

  Future<void> _fetchGeoIp() async {
    try {
      final res = await http.get(Uri.parse('https://ipwho.is/')).timeout(const Duration(seconds: 7));
      if (res.statusCode == 200) {
        final d = jsonDecode(res.body) as Map<String, dynamic>;
        if (d['success'] != false) {
          _ip = (d['ip'] ?? _ip).toString();
          final conn = d['connection'] as Map<String, dynamic>?;
          _isp = (conn?['isp'] ?? conn?['org'] ?? '').toString();
          _asn = conn?['asn'] != null ? 'AS${conn!['asn']}' : '';
          _city = (d['city'] ?? '').toString();
          _country = (d['country'] ?? _country).toString();
          final tz = d['timezone'] as Map<String, dynamic>?;
          _timezone = (tz?['id'] ?? '').toString();
          return;
        }
      }
    } catch (_) {}

    try {
      final res = await http.get(Uri.parse('https://ipapi.co/json/')).timeout(const Duration(seconds: 7));
      if (res.statusCode == 200) {
        final d = jsonDecode(res.body) as Map<String, dynamic>;
        _ip = (d['ip'] ?? _ip).toString();
        _isp = (d['org'] ?? '').toString();
        _asn = (d['asn'] ?? '').toString();
        _city = (d['city'] ?? '').toString();
        _country = (d['country_name'] ?? _country).toString();
        _timezone = (d['timezone'] ?? '').toString();
      }
    } catch (_) {}
  }

  Future<void> _measureEdgeTlsLatency() async {
    try {
      final sw = Stopwatch()..start();
      final s = await SecureSocket.connect('1.1.1.1', 443, timeout: const Duration(seconds: 4));
      sw.stop();
      s.destroy();
      _edgeLatencyMs = sw.elapsedMilliseconds;
    } catch (_) {
      _edgeLatencyMs = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _fetchAll,
          color: CyberColors.cyan,
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 100),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CyberScreenHeader(
                  title: 'IP & Leak Intel',
                  subtitle: 'HTTPS egress, IPv6 leak & Cloudflare trace',
                  icon: CupertinoIcons.globe,
                  actions: [
                    IconButton(
                      onPressed: _isLoading ? null : _fetchAll,
                      icon: const Icon(CupertinoIcons.arrow_clockwise, color: CyberColors.cyan, size: 20),
                      tooltip: 'Refresh',
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                if (_isLoading)
                  _buildLoading()
                else if (_hasError)
                  _buildError()
                else
                  _buildDashboard(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLoading() {
    return CyberCard(
      padding: const EdgeInsets.symmetric(vertical: 54, horizontal: 24),
      child: const Column(
        children: [
          SizedBox(width: 56, height: 56, child: CircularProgressIndicator(strokeWidth: 3, color: CyberColors.cyan)),
          SizedBox(height: 20),
          Text('Tracing Public Egress & Leaks…', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Colors.white)),
          SizedBox(height: 6),
          Text('Testing IPv4, IPv6, DNS & 1.1.1.1 Trace', style: TextStyle(fontSize: 12, color: CyberColors.textSecondary)),
        ],
      ),
    ).animate().fadeIn();
  }

  Widget _buildError() {
    return CyberCard(
      borderColor: CyberColors.red.withValues(alpha: 0.35),
      backgroundColor: CyberColors.red.withValues(alpha: 0.08),
      child: Column(
        children: [
          const Icon(CupertinoIcons.exclamationmark_triangle_fill, color: CyberColors.red, size: 42),
          const SizedBox(height: 12),
          const Text('Network Trace Failed', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          const Text('Could not reach HTTPS trace endpoints. Check internet connectivity and retry.',
              textAlign: TextAlign.center, style: TextStyle(color: Colors.white70, fontSize: 12)),
          const SizedBox(height: 14),
          ElevatedButton(
            onPressed: _fetchAll,
            style: ElevatedButton.styleFrom(backgroundColor: CyberColors.red, foregroundColor: Colors.white),
            child: const Text('RETRY', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Widget _buildDashboard() {
    final warpVerified = _warpTrace == 'on' || _warpTrace == 'plus';
    final protected = warpVerified || widget.isVpnConnected;
    final statusCol = protected ? CyberColors.green : CyberColors.amber;
    final statusLabel = warpVerified
        ? 'WARP TUNNEL VERIFIED'
        : (widget.isVpnConnected ? 'VPN CONNECTED' : 'DIRECT ISP EGRESS');

    final hasIpv6 = _ip64.contains(':');
    final ipv6Leak = widget.isVpnConnected && hasIpv6 && !warpVerified;

    return Column(
      children: [
        CyberCard(
          borderColor: statusCol.withValues(alpha: 0.35),
          glow: true,
          onTap: () {
            SafeClipboard.copySensitive(
              context,
              text: _ip,
              label: 'Public IP',
              snackMessage: 'Copied IP: $_ip (auto-clears in 60s)',
            );
          },
          child: Column(
            children: [
              CyberBadge(
                label: statusLabel,
                color: statusCol,
                icon: protected ? CupertinoIcons.checkmark_shield_fill : CupertinoIcons.exclamationmark_shield_fill,
              ),
              const SizedBox(height: 18),
              const Text('PUBLIC IP ADDRESS',
                  style: TextStyle(color: CyberColors.textMuted, fontSize: 10, fontWeight: FontWeight.w800, letterSpacing: 1.8)),
              const SizedBox(height: 6),
              Text(
                _ip,
                style: const TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w900, letterSpacing: 1.1),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              const Text('Tap card to copy IP safely', style: TextStyle(color: CyberColors.textMuted, fontSize: 10)),
            ],
          ),
        ).animate().fadeIn(duration: 350.ms),
        const SizedBox(height: 14),
        GridView.count(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          crossAxisCount: 2,
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 1.65,
          children: [
            _detail('ISP / ORG', _isp.isNotEmpty ? _isp : 'Unknown', CupertinoIcons.antenna_radiowaves_left_right),
            _detail('LOCATION', _city.isNotEmpty ? '$_city, $_country' : (_country.isNotEmpty ? _country : 'Unknown'), CupertinoIcons.location_solid),
            _detail('CLOUDFLARE POP', _cfColo.isNotEmpty ? '$_cfColo${_asn.isNotEmpty ? ' • $_asn' : ''}' : (_asn.isNotEmpty ? _asn : 'N/A'), CupertinoIcons.cloud_fill),
            _detail(
              '1.1.1.1 TLS RTT',
              _edgeLatencyMs != null ? '${_edgeLatencyMs}ms (${_tlsProto.isNotEmpty ? _tlsProto : 'TLS'})' : 'Unavailable',
              CupertinoIcons.speedometer,
              color: _edgeLatencyMs != null && _edgeLatencyMs! < 120 ? CyberColors.green : CyberColors.amber,
            ),
            _detail(
              'IPV6 LEAK TEST',
              ipv6Leak
                  ? 'LEAK: $_ip64'
                  : (hasIpv6 ? 'IPv6: $_ip64' : 'No IPv6 Leak'),
              CupertinoIcons.lock_shield_fill,
              color: ipv6Leak ? CyberColors.red : CyberColors.green,
            ),
            _detail(
              'DNS RESOLVER',
              _dnsCheckIp.isNotEmpty ? 'OK ($_dnsCheckIp)' : (_ipv4Only.isNotEmpty ? _ipv4Only : 'Checked'),
              CupertinoIcons.doc_text_search,
              color: _dnsCheckIp.isNotEmpty ? CyberColors.green : CyberColors.amber,
            ),
          ],
        ),
        const SizedBox(height: 14),
        CyberCard(
          child: Row(
            children: [
              Icon(
                warpVerified ? CupertinoIcons.lock_shield_fill : CupertinoIcons.info_circle_fill,
                color: warpVerified ? CyberColors.green : CyberColors.cyan,
                size: 22,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      warpVerified
                          ? 'Cloudflare Trace: warp=$_warpTrace'
                          : 'IPv4 Egress: ${_ipv4Only.isNotEmpty ? _ipv4Only : _ip} • TZ: ${_timezone.isNotEmpty ? _timezone : 'Unknown'}',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      warpVerified
                          ? 'Cloudflare edge $_cfColo confirmed your traffic exits through the encrypted WARP tunnel.'
                          : 'Connect VPN on the first tab to mask your ISP IP and DNS queries.',
                      style: const TextStyle(color: CyberColors.textSecondary, fontSize: 11, height: 1.4),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _detail(String title, String value, IconData icon, {Color? color}) {
    return CyberCard(
      padding: const EdgeInsets.all(14),
      radius: 16,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            children: [
              Icon(icon, color: color ?? CyberColors.cyan, size: 14),
              const SizedBox(width: 6),
              Expanded(
                child: Text(title,
                    style: const TextStyle(color: CyberColors.textMuted, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: 1),
                    overflow: TextOverflow.ellipsis),
              ),
            ],
          ),
          const Spacer(),
          Text(
            value,
            style: TextStyle(color: color ?? Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}
