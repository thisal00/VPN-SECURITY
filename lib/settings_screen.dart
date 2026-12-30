import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'security_logs_screen.dart';
import 'security_utils.dart';
import 'ui/cyber_theme.dart';
import 'vpn_controller.dart';
import 'warp_storage.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  static const _native = MethodChannel('com.warpshield.vpn/native');

  bool _killSwitch = false;
  bool _autoConnectWifi = true;
  bool _screenSecurity = true;
  String _dnsMode = 'malware';
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final kill = await WarpStorage.getKillSwitch();
    final auto = await WarpStorage.getAutoConnectWifi();
    final dns = await WarpStorage.getDnsMode();
    final screenSec = await ScreenSecurityService.getEnabled();
    if (mounted) {
      setState(() {
        _killSwitch = kill;
        _autoConnectWifi = auto;
        _dnsMode = dns;
        _screenSecurity = screenSec;
        _isLoading = false;
      });
    }
  }

  Future<void> _changeDns(String mode) async {
    setState(() => _dnsMode = mode);
    await WarpStorage.setDnsMode(mode);
    final vpn = VpnController.instance;
    if (vpn.isConnected && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('DNS mode saved. Reconnect tunnel to apply?'),
          backgroundColor: CyberColors.surfaceRaised,
          action: SnackBarAction(
            label: 'RECONNECT',
            textColor: CyberColors.cyan,
            onPressed: vpn.reconnect,
          ),
        ),
      );
    }
  }

  Future<void> _openSystemVpnSettings() async {
    try {
      await _native.invokeMethod('openVpnSettings');
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator(color: CyberColors.cyan));
    }

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 100),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const CyberScreenHeader(
                title: 'Settings',
                subtitle: 'Tunnel security, cross-app isolation & DNS',
                icon: CupertinoIcons.settings,
              ),
              const SizedBox(height: 20),
              const CyberSectionHeader(title: 'Connection & Kill Switch'),
              const SizedBox(height: 10),
              _switchCard(
                icon: CupertinoIcons.lock_shield,
                title: 'Android Always-On / Kill Switch',
                subtitle: 'Enable "Block connections without VPN" in Android VPN settings for kernel-level kill switch',
                value: _killSwitch,
                onChanged: (v) async {
                  setState(() => _killSwitch = v);
                  await WarpStorage.setKillSwitch(v);
                  if (v) await _openSystemVpnSettings();
                },
              ),
              const SizedBox(height: 8),
              CyberCard(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                radius: 16,
                onTap: _openSystemVpnSettings,
                child: const Row(
                  children: [
                    Icon(CupertinoIcons.shield_lefthalf_fill, color: CyberColors.cyan, size: 18),
                    SizedBox(width: 12),
                    Expanded(
                      child: Text('Open Android System VPN Settings',
                          style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600)),
                    ),
                    Icon(CupertinoIcons.arrow_up_right, color: CyberColors.textSecondary, size: 16),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              _switchCard(
                icon: CupertinoIcons.wifi,
                title: 'Auto-Shield on Unsecured Wi-Fi',
                subtitle: 'Automatically connect WARP when joining open or risky Wi-Fi networks',
                value: _autoConnectWifi,
                onChanged: (v) async {
                  setState(() => _autoConnectWifi = v);
                  await WarpStorage.setAutoConnectWifi(v);
                },
              ),
              const SizedBox(height: 22),
              const CyberSectionHeader(title: 'Cross-App & IPC Isolation'),
              const SizedBox(height: 10),
              _switchCard(
                icon: CupertinoIcons.eye_slash_fill,
                title: 'Screen & Recents Privacy (FLAG_SECURE)',
                subtitle: 'Blocks screen capture & recent-apps thumbnails from leaking IPs, cells & logs',
                value: _screenSecurity,
                onChanged: (v) async {
                  final updated = await ScreenSecurityService.setEnabled(v);
                  if (mounted) setState(() => _screenSecurity = updated);
                },
              ),
              const SizedBox(height: 8),
              CyberCard(
                padding: const EdgeInsets.all(14),
                radius: 16,
                child: Column(
                  children: [
                    _hardeningRow('Anti-Tapjacking Overlay Guard', 'filterTouchesWhenObscured', CyberColors.green),
                    const Divider(color: Colors.white10),
                    _hardeningRow('Sensitive Clipboard Guard', 'EXTRA_IS_SENSITIVE + 60s wipe', CyberColors.green),
                    const Divider(color: Colors.white10),
                    _hardeningRow('TLS-Only Network Policy', 'Cleartext HTTP & User CAs blocked', CyberColors.green),
                    const Divider(color: Colors.white10),
                    _hardeningRow('Backup & Cloud Extraction', 'Disabled (allowBackup=false)', CyberColors.green),
                  ],
                ),
              ),
              const SizedBox(height: 22),
              const CyberSectionHeader(title: 'Cloudflare DNS Mode'),
              const SizedBox(height: 10),
              _dnsOption('Block Malware (1.1.1.2)', 'Blocks phishing, malware & known malicious domains', 'malware'),
              const SizedBox(height: 8),
              _dnsOption('Malware & Adult Filter (1.1.1.3)', 'Family-safe filtering on top of malware blocking', 'family'),
              const SizedBox(height: 8),
              _dnsOption('Standard 1.1.1.1', 'Fastest recursive resolver without content filtering', 'standard'),
              const SizedBox(height: 22),
              const CyberSectionHeader(title: 'Diagnostics & Identity'),
              const SizedBox(height: 10),
              CyberCard(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                radius: 16,
                onTap: () {
                  showModalBottomSheet(
                    context: context,
                    isScrollControlled: true,
                    backgroundColor: Colors.transparent,
                    builder: (_) => const SizedBox(height: 540, child: SecurityLogsScreen()),
                  );
                },
                child: const Row(
                  children: [
                    Icon(CupertinoIcons.doc_text_fill, color: CyberColors.cyan, size: 20),
                    SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Connection & Handshake Logs', style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700)),
                          SizedBox(height: 2),
                          Text('Inspect WireGuard handshakes, endpoints & errors', style: TextStyle(color: CyberColors.textSecondary, fontSize: 11)),
                        ],
                      ),
                    ),
                    Icon(CupertinoIcons.chevron_right, color: CyberColors.textMuted, size: 16),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              CyberCard(
                padding: const EdgeInsets.all(16),
                radius: 16,
                borderColor: CyberColors.red.withValues(alpha: 0.28),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(color: CyberColors.red.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)),
                      child: const Icon(CupertinoIcons.arrow_2_circlepath_circle_fill, color: CyberColors.red, size: 20),
                    ),
                    const SizedBox(width: 14),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Reset WARP Keypair', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Colors.white)),
                          SizedBox(height: 2),
                          Text('Wipe Hardware Keystore Curve25519 keys & re-register', style: TextStyle(fontSize: 11, color: CyberColors.textSecondary)),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      onPressed: () async {
                        await VpnController.instance.resetIdentity();
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Keys wiped. A fresh Curve25519 keypair will be registered on next connect.')),
                          );
                        }
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: CyberColors.red.withValues(alpha: 0.18),
                        foregroundColor: CyberColors.red,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                          side: BorderSide(color: CyberColors.red.withValues(alpha: 0.6)),
                        ),
                      ),
                      child: const Text('Reset', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              CyberCard(
                padding: const EdgeInsets.all(14),
                radius: 16,
                child: const Row(
                  children: [
                    Icon(CupertinoIcons.checkmark_seal_fill, color: CyberColors.green, size: 18),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Security Architecture: On-device Curve25519 keygen • Android Hardware Keystore AES-256 • AmneziaWG / WireGuard kernel tunnel.',
                        style: TextStyle(color: CyberColors.textSecondary, fontSize: 11, height: 1.4),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _hardeningRow(String label, String detail, Color color) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
                Text(detail, style: const TextStyle(color: CyberColors.textSecondary, fontSize: 10)),
              ],
            ),
          ),
          CyberBadge(label: 'ENFORCED', color: color),
        ],
      ),
    );
  }

  Widget _switchCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return CyberCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      radius: 16,
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: CyberColors.cyan.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)),
            child: Icon(icon, color: CyberColors.cyan, size: 19),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Colors.white)),
                const SizedBox(height: 2),
                Text(subtitle, style: const TextStyle(fontSize: 11, color: CyberColors.textSecondary)),
              ],
            ),
          ),
          Switch(value: value, onChanged: onChanged, activeThumbColor: CyberColors.cyan),
        ],
      ),
    );
  }

  Widget _dnsOption(String title, String subtitle, String mode) {
    final selected = _dnsMode == mode;
    return CyberCard(
      padding: const EdgeInsets.all(14),
      radius: 16,
      borderColor: selected ? CyberColors.cyan.withValues(alpha: 0.5) : null,
      backgroundColor: selected ? CyberColors.cyan.withValues(alpha: 0.10) : null,
      onTap: () => _changeDns(mode),
      child: Row(
        children: [
          Icon(
            selected ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.circle,
            color: selected ? CyberColors.cyan : CyberColors.textMuted,
            size: 20,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: selected ? Colors.white : Colors.white70)),
                const SizedBox(height: 2),
                Text(subtitle, style: const TextStyle(fontSize: 11, color: CyberColors.textSecondary)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
