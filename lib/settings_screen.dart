import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'security_logs_screen.dart';
import 'security_utils.dart';
import 'ui/cyber_theme.dart';
import 'vpn_controller.dart';
import 'warp_api.dart';
import 'warp_config.dart';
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
  String _warpAccountType = 'WARP Free';
  bool _usingCustomProfile = false;
  List<String> _excludedApps = [];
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
    final acct = await WarpStorage.getWarpAccountType();
    final custom = await WarpStorage.isUsingCustomProfile();
    final excluded = await WarpStorage.getExcludedApps();
    if (mounted) {
      setState(() {
        _killSwitch = kill;
        _autoConnectWifi = auto;
        _dnsMode = dns;
        _screenSecurity = screenSec;
        _warpAccountType = acct;
        _usingCustomProfile = custom;
        _excludedApps = excluded;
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

  void _promptReconnectIfConnected(String reason) {
    final vpn = VpnController.instance;
    if (!vpn.isConnected || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$reason Reconnect to apply?'),
        backgroundColor: CyberColors.surfaceRaised,
        action: SnackBarAction(label: 'RECONNECT', textColor: CyberColors.cyan, onPressed: vpn.reconnect),
      ),
    );
  }

  // --------------------------------------------------- Split Tunneling Picker

  Future<void> _openSplitTunnelingSheet() async {
    List<Map<String, dynamic>> apps = [];
    bool loading = true;
    bool showSystem = false;
    String query = '';
    final selected = Set<String>.from(_excludedApps);

    showModalBottomSheet(
      context: context,
      backgroundColor: CyberColors.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          if (loading) {
            _native.invokeListMethod<dynamic>('getLaunchableApps').then((raw) {
              if (!ctx.mounted) return;
              setSheet(() {
                apps = (raw ?? const []).whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
                loading = false;
              });
            }).catchError((_) {
              if (ctx.mounted) setSheet(() => loading = false);
            });
          }

          final filtered = apps.where((a) {
            if (!showSystem && a['isSystem'] == true && !selected.contains(a['packageName'])) return false;
            if (query.isEmpty) return true;
            final label = (a['label'] ?? '').toString().toLowerCase();
            final pkg = (a['packageName'] ?? '').toString().toLowerCase();
            return label.contains(query) || pkg.contains(query);
          }).toList();

          return SizedBox(
            height: MediaQuery.of(ctx).size.height * 0.78,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2)))),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Split Tunneling', style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w800)),
                            Text('Selected apps bypass the VPN tunnel (ideal for banking)',
                                style: TextStyle(color: CyberColors.textSecondary, fontSize: 11)),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: () => setSheet(() => showSystem = !showSystem),
                        child: Text(showSystem ? 'Hide Sys' : 'Show Sys',
                            style: const TextStyle(color: CyberColors.cyan, fontSize: 11, fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                    onChanged: (v) => setSheet(() => query = v.trim().toLowerCase()),
                    decoration: InputDecoration(
                      hintText: 'Search installed apps…',
                      hintStyle: const TextStyle(color: CyberColors.textMuted),
                      prefixIcon: const Icon(CupertinoIcons.search, size: 17, color: CyberColors.textMuted),
                      filled: true,
                      fillColor: CyberColors.surfaceRaised,
                      contentPadding: const EdgeInsets.symmetric(vertical: 10),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Expanded(
                    child: loading
                        ? const Center(child: CircularProgressIndicator(color: CyberColors.cyan))
                        : filtered.isEmpty
                            ? const Center(child: Text('No matching apps found.', style: TextStyle(color: CyberColors.textMuted, fontSize: 12)))
                            : ListView.builder(
                                itemCount: filtered.length,
                                itemBuilder: (_, i) {
                                  final app = filtered[i];
                                  final pkg = app['packageName'].toString();
                                  final isExcl = selected.contains(pkg);
                                  return CheckboxListTile(
                                    value: isExcl,
                                    activeColor: CyberColors.cyan,
                                    checkColor: Colors.black,
                                    contentPadding: EdgeInsets.zero,
                                    title: Text(app['label'].toString(),
                                        style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600)),
                                    subtitle: Text(pkg, style: const TextStyle(color: CyberColors.textMuted, fontSize: 10)),
                                    onChanged: (v) => setSheet(() {
                                      if (v == true) {
                                        selected.add(pkg);
                                      } else {
                                        selected.remove(pkg);
                                      }
                                    }),
                                  );
                                },
                              ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: () async {
                        final list = selected.toList()..sort();
                        await WarpStorage.setExcludedApps(list);
                        if (!mounted) return;
                        setState(() => _excludedApps = list);
                        if (ctx.mounted) Navigator.pop(ctx);
                        _promptReconnectIfConnected('Split tunneling updated (${list.length} bypassed).');
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: CyberColors.cyan,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      child: Text('SAVE (${selected.length} BYPASSED)',
                          style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: 0.8)),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  // ------------------------------------------------ Custom .conf Import

  Future<void> _openCustomConfigSheet() async {
    final existing = await WarpStorage.getCustomProfile() ?? '';
    if (!mounted) return;
    final ctrl = TextEditingController(text: existing);
    String? errorMsg;

    showModalBottomSheet(
      context: context,
      backgroundColor: CyberColors.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: EdgeInsets.fromLTRB(20, 16, 20, MediaQuery.of(ctx).viewInsets.bottom + 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2)))),
              const SizedBox(height: 14),
              const Text('Custom WireGuard Profile (.conf)',
                  style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              const Text('Paste a standard wg-quick config for a self-hosted WireGuard/AmneziaWG server.',
                  style: TextStyle(color: CyberColors.textSecondary, fontSize: 11)),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                maxLines: 8,
                style: const TextStyle(color: Colors.white, fontSize: 11, fontFamily: 'monospace'),
                decoration: InputDecoration(
                  hintText: '[Interface]\nPrivateKey = ...\nAddress = 10.8.0.2/32\n\n[Peer]\nPublicKey = ...\nEndpoint = host:51820',
                  hintStyle: const TextStyle(color: CyberColors.textMuted),
                  filled: true,
                  fillColor: CyberColors.surfaceRaised,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
                ),
              ),
              if (errorMsg != null) ...[
                const SizedBox(height: 8),
                Text(errorMsg!, style: const TextStyle(color: CyberColors.red, fontSize: 11)),
              ],
              const SizedBox(height: 14),
              Row(
                children: [
                  if (_usingCustomProfile)
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () async {
                          await WarpStorage.setCustomProfile(null);
                          await VpnController.instance.reloadProfile();
                          if (!mounted) return;
                          setState(() => _usingCustomProfile = false);
                          if (ctx.mounted) Navigator.pop(ctx);
                          _promptReconnectIfConnected('Switched back to Cloudflare WARP.');
                        },
                        style: OutlinedButton.styleFrom(
                          foregroundColor: CyberColors.amber,
                          side: BorderSide(color: CyberColors.amber.withValues(alpha: 0.6)),
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        child: const Text('Use WARP', style: TextStyle(fontWeight: FontWeight.bold)),
                      ),
                    ),
                  if (_usingCustomProfile) const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: ElevatedButton(
                      onPressed: () async {
                        try {
                          WarpConfig.parseWgQuick(ctrl.text);
                          await WarpStorage.setCustomProfile(ctrl.text.trim());
                          await VpnController.instance.reloadProfile();
                          if (!mounted) return;
                          setState(() => _usingCustomProfile = true);
                          if (ctx.mounted) Navigator.pop(ctx);
                          _promptReconnectIfConnected('Custom WireGuard profile activated.');
                        } on FormatException catch (e) {
                          setSheet(() => errorMsg = e.message);
                        } catch (e) {
                          setSheet(() => errorMsg = 'Invalid config: $e');
                        }
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: CyberColors.cyan,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      child: const Text('ACTIVATE PROFILE', style: TextStyle(fontWeight: FontWeight.w800)),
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

  // ------------------------------------------------ WARP+ License Dialog

  Future<void> _openWarpPlusDialog() async {
    final ctrl = TextEditingController();
    bool activating = false;
    String? feedback;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          backgroundColor: CyberColors.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: const BorderSide(color: Colors.white12)),
          title: const Row(
            children: [
              Icon(CupertinoIcons.sparkles, color: CyberColors.cyan, size: 20),
              SizedBox(width: 8),
              Text('WARP+ License Key', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Current tier: $_warpAccountType', style: const TextStyle(color: CyberColors.textSecondary, fontSize: 12)),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: InputDecoration(
                  hintText: 'XXXXXXXX-XXXXXXXX-XXXXXXXX',
                  hintStyle: const TextStyle(color: CyberColors.textMuted),
                  filled: true,
                  fillColor: CyberColors.surfaceRaised,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                ),
              ),
              if (feedback != null) ...[
                const SizedBox(height: 8),
                Text(feedback!, style: const TextStyle(color: CyberColors.amber, fontSize: 11)),
              ],
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel', style: TextStyle(color: CyberColors.textSecondary))),
            ElevatedButton(
              onPressed: activating
                  ? null
                  : () async {
                      setDlg(() {
                        activating = true;
                        feedback = null;
                      });
                      var keys = await WarpStorage.loadKeys();
                      if (keys == null || (keys['device_id'] ?? '').isEmpty || (keys['token'] ?? '').isEmpty) {
                        final reg = await WarpApi.registerDevice();
                        if (reg.isOk) {
                          await WarpStorage.saveKeys(reg.keys!);
                          keys = reg.keys!;
                        }
                      }
                      if (keys == null || (keys['device_id'] ?? '').isEmpty) {
                        setDlg(() {
                          activating = false;
                          feedback = 'Device not registered yet. Connect once first.';
                        });
                        return;
                      }
                      final res = await WarpApi.applyWarpPlusLicense(
                        deviceId: keys['device_id']!,
                        token: keys['token']!,
                        licenseKey: ctrl.text,
                      );
                      if (res.ok) {
                        await WarpStorage.setWarpAccountType(res.accountType);
                        if (mounted) setState(() => _warpAccountType = res.accountType);
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(res.message)));
                        }
                      } else {
                        setDlg(() {
                          activating = false;
                          feedback = res.message;
                        });
                      }
                    },
              style: ElevatedButton.styleFrom(backgroundColor: CyberColors.cyan, foregroundColor: Colors.black),
              child: activating
                  ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black))
                  : const Text('Activate', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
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
                subtitle: 'Split tunneling, profiles, isolation & DNS',
                icon: CupertinoIcons.settings,
              ),
              const SizedBox(height: 20),
              const CyberSectionHeader(title: 'Tunnel Profile & Split Tunneling'),
              const SizedBox(height: 10),
              _navTile(
                icon: CupertinoIcons.square_stack_3d_up_fill,
                title: 'Split Tunneling (Bypass Apps)',
                subtitle: _excludedApps.isEmpty
                    ? 'All apps routed through encrypted tunnel'
                    : '${_excludedApps.length} app(s) excluded from VPN',
                trailing: CyberBadge(
                  label: _excludedApps.isEmpty ? 'ALL APPS' : '${_excludedApps.length} BYPASS',
                  color: _excludedApps.isEmpty ? CyberColors.cyan : CyberColors.amber,
                ),
                onTap: _openSplitTunnelingSheet,
              ),
              const SizedBox(height: 8),
              _navTile(
                icon: CupertinoIcons.doc_plaintext,
                title: 'Custom WireGuard (.conf) Profile',
                subtitle: _usingCustomProfile
                    ? 'Active: Custom WireGuard Server'
                    : 'Using Cloudflare WARP auto-registration',
                trailing: CyberBadge(
                  label: _usingCustomProfile ? 'CUSTOM' : 'WARP',
                  color: _usingCustomProfile ? CyberColors.violet : CyberColors.cyan,
                ),
                onTap: _openCustomConfigSheet,
              ),
              const SizedBox(height: 8),
              _navTile(
                icon: CupertinoIcons.sparkles,
                title: 'WARP+ License Binding',
                subtitle: 'Current tier: $_warpAccountType',
                trailing: CyberBadge(
                  label: _warpAccountType.contains('+') ? 'WARP+' : 'FREE',
                  color: _warpAccountType.contains('+') ? CyberColors.green : CyberColors.textSecondary,
                ),
                onTap: _openWarpPlusDialog,
              ),
              const SizedBox(height: 22),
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
                          Text('Wipe Hardware Keystore Curve25519 keys & custom profile', style: TextStyle(fontSize: 11, color: CyberColors.textSecondary)),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        await VpnController.instance.resetIdentity();
                        if (!mounted) return;
                        setState(() {
                          _usingCustomProfile = false;
                          _warpAccountType = 'WARP Free';
                        });
                        messenger.showSnackBar(
                          const SnackBar(content: Text('Keys wiped. A fresh Curve25519 keypair will be registered on next connect.')),
                        );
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
                        'Security Architecture: On-device Curve25519 keygen • Android Hardware Keystore AES-256 • Quick Settings Tile • AmneziaWG kernel tunnel.',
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

  Widget _navTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required Widget trailing,
    required VoidCallback onTap,
  }) {
    return CyberCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      radius: 16,
      onTap: onTap,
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
          const SizedBox(width: 8),
          trailing,
        ],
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
