import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:wifi_scan/wifi_scan.dart';

import 'ui/cyber_theme.dart';
import 'vpn_controller.dart';
import 'warp_storage.dart';
import 'wifi_security_service.dart';

class WifiScannerScreen extends StatefulWidget {
  final VoidCallback onAutoShield;
  final bool isVpnConnected;

  const WifiScannerScreen({
    super.key,
    required this.onAutoShield,
    required this.isVpnConnected,
  });

  @override
  State<WifiScannerScreen> createState() => _WifiScannerScreenState();
}

class _WifiScannerScreenState extends State<WifiScannerScreen> {
  bool _isScanning = true;
  WifiScanResult? _result;
  List<WiFiAccessPoint> _surroundingNetworks = [];
  bool _locationDenied = false;

  @override
  void initState() {
    super.initState();
    _runScan();
  }

  Future<void> _runScan() async {
    if (!mounted) return;
    setState(() {
      _isScanning = true;
      _locationDenied = false;
    });

    var status = await Permission.locationWhenInUse.status;
    if (!status.isGranted) {
      status = await Permission.locationWhenInUse.request();
    }

    final denied = status.isDenied || status.isPermanentlyDenied;
    final surrounding = denied ? <WiFiAccessPoint>[] : await WifiSecurityService.scanSurroundingNetworks();
    final scan = await WifiSecurityService.scanCurrentNetwork(scannedAps: surrounding);

    if (mounted) {
      setState(() {
        _locationDenied = denied;
        _result = scan;
        _surroundingNetworks = surrounding;
        _isScanning = false;
      });
    }
  }

  Color _scoreColor(int score) {
    if (score >= 80) return CyberColors.green;
    if (score >= 50) return CyberColors.amber;
    return CyberColors.red;
  }

  String _scoreLabel(int score) {
    if (score >= 80) return 'SECURE';
    if (score >= 50) return 'MODERATE RISK';
    return 'HIGH RISK';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _runScan,
          color: CyberColors.cyan,
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 100),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CyberScreenHeader(
                  title: 'Wi-Fi Audit & Connect',
                  subtitle: 'Inspect security & join networks in-app',
                  icon: CupertinoIcons.wifi,
                  actions: [
                    IconButton(
                      onPressed: WifiSecurityService.openWifiSettings,
                      icon: const Icon(CupertinoIcons.slider_horizontal_3, color: CyberColors.textSecondary, size: 20),
                      tooltip: 'System Wi-Fi Panel',
                    ),
                    IconButton(
                      onPressed: _isScanning ? null : _runScan,
                      icon: const Icon(CupertinoIcons.arrow_clockwise, color: CyberColors.cyan, size: 20),
                      tooltip: 'Rescan',
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (_isScanning)
                  _buildScanningCard()
                else if (_result != null) ...[
                  _buildRiskCard(),
                  const SizedBox(height: 14),
                  _buildAuditChecks(),
                  const SizedBox(height: 16),
                  _buildShieldButton(),
                  if (_result!.issues.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    _buildIssuesCard(),
                  ],
                  const SizedBox(height: 22),
                  if (_locationDenied) _buildLocationPrompt(),
                  _buildNearbySection(),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildScanningCard() {
    return CyberCard(
      padding: const EdgeInsets.symmetric(vertical: 54, horizontal: 24),
      child: const Column(
        children: [
          SizedBox(
            width: 56,
            height: 56,
            child: CircularProgressIndicator(strokeWidth: 3, color: CyberColors.cyan),
          ),
          SizedBox(height: 20),
          Text('Auditing Network & Radios…', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Colors.white)),
          SizedBox(height: 6),
          Text(
            'Checking Wi-Fi encryption, DNS integrity, Evil Twin APs & TLS',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: CyberColors.textSecondary),
          ),
        ],
      ),
    ).animate().fadeIn();
  }

  Widget _buildRiskCard() {
    final r = _result!;
    final color = _scoreColor(r.securityScore);
    return CyberCard(
      borderColor: color.withValues(alpha: 0.35),
      glow: true,
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(r.ssid, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: Colors.white), overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 3),
                    Text(
                      r.isWifi ? 'Gateway ${r.gatewayIp} • IP ${r.ipAddress}' : 'BSSID: ${r.bssid}',
                      style: const TextStyle(fontSize: 11, color: CyberColors.textSecondary),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              CyberBadge(label: _scoreLabel(r.securityScore), color: color),
            ],
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              SizedBox(
                width: 94,
                height: 94,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    SizedBox(
                      width: 94,
                      height: 94,
                      child: CircularProgressIndicator(
                        value: r.securityScore / 100.0,
                        strokeWidth: 8,
                        backgroundColor: Colors.white10,
                        valueColor: AlwaysStoppedAnimation<Color>(color),
                      ),
                    ),
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('${r.securityScore}%', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: color)),
                        const Text('SCORE', style: TextStyle(fontSize: 8, color: CyberColors.textMuted, letterSpacing: 1.2)),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 18),
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _radioChip(CupertinoIcons.lock_fill, r.encryptionType),
                    if (r.bandLabel != null) _radioChip(CupertinoIcons.waveform_path, r.bandLabel!),
                    if (r.rssi != null) _radioChip(CupertinoIcons.wifi, '${r.rssi} dBm'),
                    if (r.linkSpeedMbps != null) _radioChip(CupertinoIcons.bolt_fill, '${r.linkSpeedMbps} Mbps'),
                    if (r.wifiStandard != null) _radioChip(CupertinoIcons.sparkles, r.wifiStandard!),
                    if (r.isWifi && r.bssid != 'Unavailable' && r.ssid != 'Connected Wi-Fi')
                      GestureDetector(
                        onTap: () async {
                          if (r.isBssidPinned) {
                            await WarpStorage.unpinBssid(r.ssid);
                          } else {
                            await WarpStorage.pinBssid(r.ssid, r.bssid);
                          }
                          await _runScan();
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                          decoration: BoxDecoration(
                            color: (r.isBssidPinned ? CyberColors.green : CyberColors.cyan).withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: (r.isBssidPinned ? CyberColors.green : CyberColors.cyan).withValues(alpha: 0.35),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(r.isBssidPinned ? CupertinoIcons.pin_fill : CupertinoIcons.pin,
                                  size: 12, color: r.isBssidPinned ? CyberColors.green : CyberColors.cyan),
                              const SizedBox(width: 5),
                              Text(
                                r.isBssidPinned ? 'BSSID Pinned' : 'Pin Router BSSID',
                                style: TextStyle(
                                  color: r.isBssidPinned ? CyberColors.green : CyberColors.cyan,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    ).animate().fadeIn(duration: 350.ms);
  }

  Widget _radioChip(IconData icon, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: CyberColors.cyan),
          const SizedBox(width: 5),
          Text(label, style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  Widget _buildAuditChecks() {
    final r = _result!;
    return Column(
      children: [
        _checkTile(
          CupertinoIcons.lock_fill,
          'Wireless Encryption',
          r.encryptionType,
          r.isOpenNetwork ? 'UNSECURED' : 'PROTECTED',
          !r.isOpenNetwork,
        ),
        const SizedBox(height: 8),
        _checkTile(
          CupertinoIcons.doc_text_search,
          'DNS Integrity',
          r.isDnsHijacked ? 'DNS anomaly or captive block' : 'Resolving cleanly',
          r.isDnsHijacked ? 'ISSUE' : 'PASS',
          !r.isDnsHijacked,
        ),
        const SizedBox(height: 8),
        _checkTile(
          CupertinoIcons.antenna_radiowaves_left_right,
          'Evil Twin / Rogue AP',
          r.isRogueAp ? 'Duplicate open AP or spoofed BSSID' : 'No Evil Twin detected',
          r.isRogueAp ? 'WARNING' : 'CLEAR',
          !r.isRogueAp,
        ),
        const SizedBox(height: 8),
        _checkTile(
          CupertinoIcons.lock_shield_fill,
          'TLS Certificate Check',
          r.isSslStripped ? 'TLS interception / captive proxy' : 'Cloudflare 1.1.1.1 cert valid',
          r.isSslStripped ? 'RISK' : 'SAFE',
          !r.isSslStripped,
        ),
      ],
    );
  }

  Widget _checkTile(IconData icon, String title, String subtitle, String badge, bool ok) {
    final col = ok ? CyberColors.green : CyberColors.red;
    return CyberCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      radius: 16,
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: col.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(10)),
            child: Icon(icon, color: col, size: 17),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Colors.white)),
                const SizedBox(height: 2),
                Text(subtitle, style: const TextStyle(fontSize: 11, color: CyberColors.textSecondary), overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
          CyberBadge(label: badge, color: col),
        ],
      ),
    );
  }

  Widget _buildShieldButton() {
    final connected = widget.isVpnConnected;
    return Container(
      width: double.infinity,
      height: 52,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(
          colors: connected
              ? [const Color(0xFF0284C7), CyberColors.cyan]
              : [CyberColors.violet, CyberColors.cyan],
        ),
        boxShadow: [BoxShadow(color: CyberColors.cyan.withValues(alpha: 0.25), blurRadius: 18, offset: const Offset(0, 4))],
      ),
      child: ElevatedButton.icon(
        onPressed: widget.onAutoShield,
        icon: Icon(connected ? CupertinoIcons.checkmark_shield_fill : CupertinoIcons.shield_fill, color: Colors.white, size: 19),
        label: Text(
          connected ? 'WARP SHIELD ACTIVE' : 'PROTECT THIS NETWORK WITH WARP',
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: Colors.white, letterSpacing: 0.9),
        ),
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.transparent,
          shadowColor: Colors.transparent,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        ),
      ),
    );
  }

  Widget _buildIssuesCard() {
    return CyberCard(
      borderColor: CyberColors.red.withValues(alpha: 0.35),
      backgroundColor: CyberColors.red.withValues(alpha: 0.08),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(CupertinoIcons.exclamationmark_triangle_fill, color: CyberColors.red, size: 17),
              SizedBox(width: 8),
              Text('Security Advisories', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: CyberColors.red)),
            ],
          ),
          const SizedBox(height: 8),
          ..._result!.issues.map((issue) => Padding(
                padding: const EdgeInsets.only(bottom: 5),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('• ', style: TextStyle(color: CyberColors.red)),
                    Expanded(child: Text(issue, style: const TextStyle(fontSize: 11, color: Colors.white70, height: 1.4))),
                  ],
                ),
              )),
        ],
      ),
    );
  }

  Widget _buildLocationPrompt() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: CyberCard(
        borderColor: CyberColors.amber.withValues(alpha: 0.35),
        backgroundColor: CyberColors.amber.withValues(alpha: 0.08),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(CupertinoIcons.location_slash_fill, color: CyberColors.amber, size: 20),
                SizedBox(width: 8),
                Text('Location Permission Needed', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: CyberColors.amber)),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              'Android requires Location access to scan and connect to nearby Wi-Fi networks.',
              style: TextStyle(fontSize: 12, color: Colors.white70),
            ),
            const SizedBox(height: 10),
            ElevatedButton(
              onPressed: openAppSettings,
              style: ElevatedButton.styleFrom(backgroundColor: CyberColors.amber, foregroundColor: Colors.black),
              child: const Text('Open App Settings', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNearbySection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CyberSectionHeader(
          title: 'Nearby Wi-Fi (${_surroundingNetworks.length})',
          trailing: const Text('Tap to Connect', style: TextStyle(color: CyberColors.textSecondary, fontSize: 11)),
        ),
        const SizedBox(height: 10),
        if (_surroundingNetworks.isEmpty)
          CyberCard(
            child: Row(
              children: [
                const Icon(CupertinoIcons.wifi_slash, color: CyberColors.textMuted, size: 22),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    'No nearby Wi-Fi scan results returned yet. Pull down to refresh or open System Wi-Fi.',
                    style: TextStyle(color: CyberColors.textSecondary, fontSize: 12),
                  ),
                ),
              ],
            ),
          )
        else
          ..._surroundingNetworks.take(15).map((ap) {
            final sec = WifiSecurityService.parseSecurity(ap.capabilities);
            final isOpen = sec == WifiSecurityKind.open || sec == WifiSecurityKind.wep;
            final col = sec == WifiSecurityKind.wpa3
                ? CyberColors.green
                : (isOpen ? CyberColors.red : CyberColors.cyan);
            final isCurrent = _result?.ssid == ap.ssid && ap.ssid.isNotEmpty;
            final freqBand = ap.frequency >= 5925 ? '6G' : (ap.frequency >= 4900 ? '5G' : '2.4G');

            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: CyberCard(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                radius: 16,
                borderColor: isCurrent ? CyberColors.cyan.withValues(alpha: 0.45) : null,
                onTap: () => _openConnectSheet(ap, sec),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(color: col.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(11)),
                      child: Icon(
                        isOpen ? CupertinoIcons.lock_open_fill : CupertinoIcons.lock_fill,
                        color: col,
                        size: 18,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  ap.ssid.isNotEmpty ? ap.ssid : 'Hidden Network',
                                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Colors.white),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (isCurrent) const CyberBadge(label: 'ACTIVE', color: CyberColors.cyan),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Text(
                                WifiSecurityService.securityLabel(sec),
                                style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: col),
                              ),
                              Text(' • $freqBand • ${ap.level} dBm',
                                  style: const TextStyle(fontSize: 10, color: CyberColors.textSecondary)),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: CyberColors.cyan.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: CyberColors.cyan.withValues(alpha: 0.3)),
                      ),
                      child: Text(
                        isCurrent ? 'Inspect' : 'Connect',
                        style: const TextStyle(color: CyberColors.cyan, fontSize: 11, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }),
      ],
    );
  }

  void _openConnectSheet(WiFiAccessPoint ap, WifiSecurityKind sec) {
    final ssidController = TextEditingController(text: ap.ssid);
    final passController = TextEditingController();
    final needsPassword = sec == WifiSecurityKind.wpa3 ||
        sec == WifiSecurityKind.wpa2 ||
        sec == WifiSecurityKind.wpa ||
        sec == WifiSecurityKind.wep;
    final isRisky = sec == WifiSecurityKind.open || sec == WifiSecurityKind.wep;
    bool obscure = true;
    bool autoShieldAfter = isRisky;
    bool connecting = false;
    String? feedback;

    showModalBottomSheet(
      context: context,
      backgroundColor: CyberColors.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: EdgeInsets.fromLTRB(20, 16, 20, MediaQuery.of(ctx).viewInsets.bottom + 26),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(ap.ssid.isNotEmpty ? ap.ssid : 'Hidden Wi-Fi',
                            style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800)),
                        const SizedBox(height: 2),
                        Text('${WifiSecurityService.securityLabel(sec)} • ${ap.level} dBm • ${ap.bssid}',
                            style: const TextStyle(color: CyberColors.textSecondary, fontSize: 11)),
                      ],
                    ),
                  ),
                  IconButton(onPressed: () => Navigator.pop(ctx), icon: const Icon(CupertinoIcons.xmark_circle_fill, color: Colors.white38)),
                ],
              ),
              if (isRisky) ...[
                const SizedBox(height: 12),
                CyberCard(
                  padding: const EdgeInsets.all(12),
                  radius: 14,
                  borderColor: CyberColors.red.withValues(alpha: 0.4),
                  backgroundColor: CyberColors.red.withValues(alpha: 0.10),
                  child: const Row(
                    children: [
                      Icon(CupertinoIcons.exclamationmark_shield_fill, color: CyberColors.red, size: 18),
                      SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Unencrypted / weak network. Traffic can be sniffed without Secure+ VPN.',
                          style: TextStyle(color: Colors.white70, fontSize: 11),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (ap.ssid.isEmpty) ...[
                const SizedBox(height: 14),
                TextField(
                  controller: ssidController,
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(
                    labelText: 'Hidden SSID Name',
                    labelStyle: const TextStyle(color: CyberColors.textSecondary),
                    filled: true,
                    fillColor: CyberColors.surfaceRaised,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
                  ),
                ),
              ],
              if (needsPassword) ...[
                const SizedBox(height: 14),
                TextField(
                  controller: passController,
                  obscureText: obscure,
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(
                    labelText: 'Wi-Fi Password',
                    labelStyle: const TextStyle(color: CyberColors.textSecondary),
                    filled: true,
                    fillColor: CyberColors.surfaceRaised,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
                    suffixIcon: IconButton(
                      icon: Icon(obscure ? CupertinoIcons.eye : CupertinoIcons.eye_slash, color: CyberColors.textSecondary, size: 18),
                      onPressed: () => setSheet(() => obscure = !obscure),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Auto-activate WARP Shield after joining', style: TextStyle(color: Colors.white, fontSize: 13)),
                value: autoShieldAfter,
                activeThumbColor: CyberColors.cyan,
                onChanged: (v) => setSheet(() => autoShieldAfter = v),
              ),
              if (feedback != null) ...[
                const SizedBox(height: 6),
                Text(feedback!, style: const TextStyle(color: CyberColors.amber, fontSize: 12)),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: WifiSecurityService.openWifiSettings,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white70,
                        side: const BorderSide(color: Colors.white24),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      child: const Text('System Wi-Fi'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: ElevatedButton(
                      onPressed: connecting
                          ? null
                          : () async {
                              final targetSsid = ssidController.text.trim();
                              if (targetSsid.isEmpty) {
                                setSheet(() => feedback = 'Enter the network SSID');
                                return;
                              }
                              if (needsPassword && passController.text.length < 8 && sec != WifiSecurityKind.wep) {
                                setSheet(() => feedback = 'WPA/WPA2/WPA3 passwords need at least 8 characters');
                                return;
                              }
                              HapticFeedback.mediumImpact();
                              setSheet(() {
                                connecting = true;
                                feedback = null;
                              });
                              try {
                                final res = await WifiSecurityService.connectToWifi(
                                  ssid: targetSsid,
                                  password: passController.text,
                                  security: sec,
                                );
                                if (!ctx.mounted) return;
                                if (res == 'saved' || res == 'connecting' || res == 'suggested') {
                                  Navigator.pop(ctx);
                                  if (mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text('Joining "$targetSsid"…'),
                                        backgroundColor: CyberColors.surfaceRaised,
                                      ),
                                    );
                                  }
                                  if (autoShieldAfter && !VpnController.instance.isConnected) {
                                    VpnController.instance.connect();
                                  }
                                  Future.delayed(const Duration(seconds: 2), _runScan);
                                } else {
                                  setSheet(() {
                                    connecting = false;
                                    feedback = res == 'cancelled'
                                        ? 'Cancelled in Android network prompt.'
                                        : 'Status: $res — try System Wi-Fi if needed.';
                                  });
                                }
                              } catch (e) {
                                if (ctx.mounted) {
                                  setSheet(() {
                                    connecting = false;
                                    feedback = 'Error: $e';
                                  });
                                }
                              }
                            },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: CyberColors.cyan,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      child: connecting
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black))
                          : const Text('CONNECT NOW', style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 0.8)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
