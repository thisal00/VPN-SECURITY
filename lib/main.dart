import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';

import 'auto_protection_service.dart';
import 'network_intel_screen.dart';
import 'network_scanner_screen.dart';
import 'security_logs_screen.dart';
import 'settings_screen.dart';
import 'splash_screen.dart';
import 'spy_camera_detector.dart';
import 'ui/cyber_theme.dart';
import 'vpn_controller.dart';
import 'warp_config.dart';
import 'warp_storage.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
  ));
  runApp(const WarpShieldApp());
}

class WarpShieldApp extends StatelessWidget {
  const WarpShieldApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Secure+ Cyber Shield',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: CyberColors.bgBottom,
        colorScheme: const ColorScheme.dark(
          primary: CyberColors.cyan,
          secondary: CyberColors.violet,
          surface: CyberColors.surface,
        ),
      ),
      home: const SplashScreen(),
    );
  }
}

class MainSuperAppShell extends StatefulWidget {
  const MainSuperAppShell({super.key});

  @override
  State<MainSuperAppShell> createState() => _MainSuperAppShellState();
}

class _MainSuperAppShellState extends State<MainSuperAppShell> {
  final VpnController _vpn = VpnController.instance;
  int _currentTab = 0;
  Timer? _clockTimer;

  @override
  void initState() {
    super.initState();
    _vpn.init();
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _vpn.isConnected) setState(() {});
    });
    AutoProtectionService.startMonitoring(
      onUntrustedWifiDetected: (ssid) {
        if (!_vpn.isConnected && !_vpn.isBusy && !_vpn.userManuallyDisconnected) {
          _vpn.log('Unsecured Wi-Fi ($ssid) detected — engaging Auto-Shield', LogLevel.warn);
          _vpn.connect(auto: true);
        }
      },
      onNetworkChanged: _vpn.recoverOnNetworkSwitch,
    );
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    AutoProtectionService.stopMonitoring();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _vpn,
      builder: (context, _) {
        final glow = _vpn.isConnected
            ? CyberColors.cyan
            : (_vpn.state == VpnState.error ? CyberColors.red : CyberColors.violet);

        return Scaffold(
          extendBody: true,
          backgroundColor: CyberColors.bgBottom,
          body: CyberBackground(
            glowColor: glow,
            child: IndexedStack(
              index: _currentTab,
              children: [
                VpnDashboard(
                  vpn: _vpn,
                  onOpenSignals: () => setState(() => _currentTab = 1),
                  onOpenLogs: () => _openLogsSheet(context),
                ),
                NetworkScannerScreen(
                  isVpnConnected: _vpn.isConnected,
                  onAutoShield: () {
                    setState(() => _currentTab = 0);
                    if (!_vpn.isConnected && !_vpn.isBusy) _vpn.connect();
                  },
                ),
                const SpyCameraDetector(),
                NetworkIntelScreen(isVpnConnected: _vpn.isConnected),
                const SettingsScreen(),
              ],
            ),
          ),
          bottomNavigationBar: _buildBottomNav(),
        );
      },
    );
  }

  void _openLogsSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const SizedBox(height: 540, child: SecurityLogsScreen()),
    );
  }

  Widget _buildBottomNav() {
    return Container(
      decoration: BoxDecoration(
        color: CyberColors.surface.withValues(alpha: 0.94),
        border: Border(top: BorderSide(color: Colors.white.withValues(alpha: 0.08))),
      ),
      child: BottomNavigationBar(
        currentIndex: _currentTab,
        onTap: (i) {
          HapticFeedback.selectionClick();
          setState(() => _currentTab = i);
        },
        backgroundColor: Colors.transparent,
        elevation: 0,
        type: BottomNavigationBarType.fixed,
        selectedItemColor: CyberColors.cyan,
        unselectedItemColor: CyberColors.textMuted,
        selectedLabelStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
        unselectedLabelStyle: const TextStyle(fontSize: 10),
        items: const [
          BottomNavigationBarItem(icon: Icon(CupertinoIcons.shield_fill), label: 'VPN'),
          BottomNavigationBarItem(icon: Icon(CupertinoIcons.antenna_radiowaves_left_right), label: 'Signals'),
          BottomNavigationBarItem(icon: Icon(CupertinoIcons.video_camera), label: 'Spy Cam'),
          BottomNavigationBarItem(icon: Icon(CupertinoIcons.globe), label: 'IP Intel'),
          BottomNavigationBarItem(icon: Icon(CupertinoIcons.settings), label: 'Settings'),
        ],
      ),
    );
  }
}

class VpnDashboard extends StatelessWidget {
  final VpnController vpn;
  final VoidCallback onOpenSignals;
  final VoidCallback onOpenLogs;

  const VpnDashboard({
    super.key,
    required this.vpn,
    required this.onOpenSignals,
    required this.onOpenLogs,
  });

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 98),
        child: Column(
          children: [
            _buildTopBar(),
            const SizedBox(height: 16),
            _buildServerCard(context),
            const SizedBox(height: 26),
            _buildPowerButton(),
            const SizedBox(height: 18),
            if (vpn.lastError != null && vpn.state == VpnState.error) ...[
              _buildErrorCard(vpn.lastError!),
              const SizedBox(height: 14),
            ],
            if (vpn.isConnected) _buildSpeedCard() else _buildStatusCard(),
            const SizedBox(height: 14),
            _buildInfoRow(),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar() {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(9),
          decoration: BoxDecoration(
            color: CyberColors.cyan.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: CyberColors.cyan.withValues(alpha: 0.3)),
          ),
          child: const Icon(CupertinoIcons.lock_shield_fill, color: CyberColors.cyan, size: 22),
        ),
        const SizedBox(width: 12),
        const Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('SECURE+ CYBER SHIELD',
                  style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w900, letterSpacing: 0.6)),
              Text('CLOUDFLARE WARP • AMNEZIAWG',
                  style: TextStyle(color: CyberColors.textSecondary, fontSize: 10, letterSpacing: 1.2)),
            ],
          ),
        ),
        IconButton(
          onPressed: onOpenLogs,
          tooltip: 'Tunnel Logs',
          icon: const Icon(CupertinoIcons.doc_text, color: CyberColors.textSecondary, size: 20),
        ),
        GestureDetector(
          onTap: () {
            HapticFeedback.selectionClick();
            onOpenSignals();
          },
          child: const CyberBadge(label: 'AUDIT', color: CyberColors.green, icon: CupertinoIcons.wifi),
        ),
      ],
    );
  }

  Widget _buildServerCard(BuildContext context) {
    final endpoint = vpn.config?.endpoint ?? WarpConfig.failoverEndpoints.first;
    final ping = vpn.pingMs;
    final pingCol = ping > 0 && ping < 100
        ? CyberColors.green
        : (ping >= 100 ? CyberColors.amber : CyberColors.textSecondary);

    return CyberCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      radius: 18,
      onTap: () => _openEndpointSheet(context),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: CyberColors.cyan.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(CupertinoIcons.globe, color: CyberColors.cyan, size: 18),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  vpn.config?.isCustom == true ? 'CUSTOM WIREGUARD SERVER' : 'CLOUDFLARE EDGE ENDPOINT',
                  style: const TextStyle(color: CyberColors.textMuted, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: 1.2),
                ),
                const SizedBox(height: 2),
                Text(endpoint, style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700)),
              ],
            ),
          ),
          GestureDetector(
            onTap: vpn.measurePing,
            child: Row(
              children: [
                if (vpn.pinging)
                  const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 1.5, color: CyberColors.cyan))
                else ...[
                  Text(
                    ping > 0 ? '${ping}ms' : (ping == 0 ? '...' : 'N/A'),
                    style: TextStyle(color: pingCol, fontSize: 12, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(width: 6),
                  const Icon(CupertinoIcons.chevron_down, color: CyberColors.textMuted, size: 14),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPowerButton() {
    final connected = vpn.isConnected;
    final busy = vpn.isBusy;
    final isErr = vpn.state == VpnState.error;

    final accent = connected
        ? CyberColors.cyan
        : (busy ? CyberColors.violet : (isErr ? CyberColors.red : CyberColors.textSecondary));

    final label = switch (vpn.state) {
      VpnState.disconnected => 'TAP TO PROTECT',
      VpnState.registering => 'REGISTERING…',
      VpnState.connecting => 'HANDSHAKING…',
      VpnState.connected => 'PROTECTED',
      VpnState.disconnecting => 'STOPPING…',
      VpnState.error => 'RETRY CONNECT',
    };

    return Column(
      children: [
        GestureDetector(
          onTap: () {
            HapticFeedback.mediumImpact();
            vpn.toggle();
          },
          child: SizedBox(
            width: 214,
            height: 214,
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (connected || busy)
                  Container(
                    width: 210,
                    height: 210,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        colors: [accent.withValues(alpha: 0.22), Colors.transparent],
                        stops: const [0.45, 1.0],
                      ),
                    ),
                  ).animate(onPlay: (c) => c.repeat(reverse: true)).scale(
                        begin: const Offset(0.94, 0.94),
                        end: const Offset(1.06, 1.06),
                        duration: 1800.ms,
                      ),
                Container(
                  width: 168,
                  height: 168,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: connected
                          ? [CyberColors.cyan.withValues(alpha: 0.24), CyberColors.violet.withValues(alpha: 0.16)]
                          : [CyberColors.surfaceRaised, CyberColors.surface],
                    ),
                    border: Border.all(
                      color: connected ? CyberColors.cyan : accent.withValues(alpha: 0.45),
                      width: 2,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: connected ? CyberColors.cyan.withValues(alpha: 0.34) : Colors.black45,
                        blurRadius: 28,
                        spreadRadius: 2,
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (busy)
                        SizedBox(
                          width: 44,
                          height: 44,
                          child: CircularProgressIndicator(strokeWidth: 3, color: accent),
                        )
                      else
                        Icon(
                          connected ? CupertinoIcons.shield_fill : CupertinoIcons.power,
                          size: 54,
                          color: connected ? Colors.white : accent,
                        ),
                      const SizedBox(height: 10),
                      Text(
                        label,
                        style: TextStyle(
                          color: connected ? CyberColors.cyan : Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.2,
                        ),
                      ),
                      if (connected) ...[
                        const SizedBox(height: 4),
                        Text(
                          formatDuration(vpn.uptime),
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        if (busy)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Tap ring to cancel',
              style: const TextStyle(color: CyberColors.textMuted, fontSize: 11),
            ),
          ),
      ],
    );
  }

  Widget _buildErrorCard(String err) {
    return CyberCard(
      padding: const EdgeInsets.all(14),
      radius: 16,
      borderColor: CyberColors.red.withValues(alpha: 0.45),
      backgroundColor: CyberColors.red.withValues(alpha: 0.10),
      child: Row(
        children: [
          const Icon(CupertinoIcons.exclamationmark_triangle_fill, color: CyberColors.red, size: 18),
          const SizedBox(width: 10),
          Expanded(child: Text(err, style: const TextStyle(color: Colors.white70, fontSize: 12))),
        ],
      ),
    );
  }

  Widget _buildSpeedCard() {
    final maxY = max(
      1.0,
      [...vpn.downHistory, ...vpn.upHistory].reduce(max) * 1.3,
    );
    return CyberCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('DOWNLOAD', style: TextStyle(color: CyberColors.textMuted, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: 1)),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(vpn.downMbps.toStringAsFixed(2),
                          style: const TextStyle(color: CyberColors.cyan, fontSize: 20, fontWeight: FontWeight.w900, fontFeatures: [FontFeature.tabularFigures()])),
                      const SizedBox(width: 4),
                      const Text('Mbps ↓', style: TextStyle(color: CyberColors.cyan, fontSize: 11)),
                    ],
                  ),
                ],
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  const Text('UPLOAD', style: TextStyle(color: CyberColors.textMuted, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: 1)),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(vpn.upMbps.toStringAsFixed(2),
                          style: const TextStyle(color: CyberColors.violet, fontSize: 20, fontWeight: FontWeight.w900, fontFeatures: [FontFeature.tabularFigures()])),
                      const SizedBox(width: 4),
                      const Text('Mbps ↑', style: TextStyle(color: CyberColors.violet, fontSize: 11)),
                    ],
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 82,
            child: LineChart(
              LineChartData(
                gridData: const FlGridData(show: false),
                titlesData: const FlTitlesData(show: false),
                borderData: FlBorderData(show: false),
                minY: 0,
                maxY: maxY,
                lineBarsData: [
                  LineChartBarData(
                    spots: [for (int i = 0; i < vpn.downHistory.length; i++) FlSpot(i.toDouble(), vpn.downHistory[i])],
                    isCurved: true,
                    color: CyberColors.cyan,
                    barWidth: 2,
                    dotData: const FlDotData(show: false),
                    belowBarData: BarAreaData(show: true, color: CyberColors.cyan.withValues(alpha: 0.12)),
                  ),
                  LineChartBarData(
                    spots: [for (int i = 0; i < vpn.upHistory.length; i++) FlSpot(i.toDouble(), vpn.upHistory[i])],
                    isCurved: true,
                    color: CyberColors.violet,
                    barWidth: 2,
                    dotData: const FlDotData(show: false),
                    belowBarData: BarAreaData(show: true, color: CyberColors.violet.withValues(alpha: 0.10)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusCard() {
    return CyberCard(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: CyberColors.amber.withValues(alpha: 0.12), shape: BoxShape.circle),
            child: const Icon(CupertinoIcons.shield_slash, color: CyberColors.amber, size: 22),
          ),
          const SizedBox(width: 14),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Connection Unencrypted', style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700)),
                SizedBox(height: 2),
                Text('Tap the power shield above to start your encrypted WireGuard tunnel',
                    style: TextStyle(color: CyberColors.textSecondary, fontSize: 11)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInfoRow() {
    return Row(
      children: [
        Expanded(
          child: CyberCard(
            padding: const EdgeInsets.all(14),
            radius: 16,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('PROTOCOL', style: TextStyle(color: CyberColors.textMuted, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: 1.2)),
                const SizedBox(height: 5),
                Row(
                  children: [
                    Icon(CupertinoIcons.lock_fill, color: vpn.isConnected ? CyberColors.green : CyberColors.textSecondary, size: 14),
                    const SizedBox(width: 6),
                    const Flexible(
                      child: Text('WireGuard + AWG', style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: CyberCard(
            padding: const EdgeInsets.all(14),
            radius: 16,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(vpn.isConnected ? 'TUNNEL TRAFFIC' : 'KEYSTORE',
                    style: const TextStyle(color: CyberColors.textMuted, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: 1.2)),
                const SizedBox(height: 5),
                Row(
                  children: [
                    Icon(vpn.isConnected ? CupertinoIcons.graph_square_fill : CupertinoIcons.device_phone_portrait,
                        color: CyberColors.cyan, size: 14),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        vpn.isConnected ? '↓${formatBytes(vpn.totalRx)} ↑${formatBytes(vpn.totalTx)}' : 'Hardware AES-256',
                        style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  void _openEndpointSheet(BuildContext context) {
    final current = vpn.config?.endpoint ?? WarpConfig.failoverEndpoints.first;
    final latencies = <String, int?>{};
    bool probing = false;

    showModalBottomSheet(
      context: context,
      backgroundColor: CyberColors.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          Future<void> probeAll() async {
            if (probing) return;
            setSheet(() => probing = true);
            await Future.wait(WarpConfig.failoverEndpoints.map((ep) async {
              final parts = ep.split(':');
              try {
                final sw = Stopwatch()..start();
                final s = await Socket.connect(parts[0], 443, timeout: const Duration(seconds: 2));
                sw.stop();
                s.destroy();
                latencies[ep] = sw.elapsedMilliseconds;
              } catch (_) {
                latencies[ep] = -1;
              }
            }));
            if (ctx.mounted) setSheet(() => probing = false);
          }

          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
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
                          Text('Cloudflare WARP Endpoints', style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w800)),
                          Text('Switch UDP port if your ISP throttles port 2408', style: TextStyle(color: CyberColors.textSecondary, fontSize: 11)),
                        ],
                      ),
                    ),
                    TextButton.icon(
                      onPressed: probing ? null : probeAll,
                      icon: probing
                          ? const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2, color: CyberColors.cyan))
                          : const Icon(CupertinoIcons.speedometer, size: 15, color: CyberColors.cyan),
                      label: const Text('Test All', style: TextStyle(color: CyberColors.cyan, fontWeight: FontWeight.bold, fontSize: 12)),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: WarpConfig.failoverEndpoints.length,
                    itemBuilder: (_, i) {
                      final ep = WarpConfig.failoverEndpoints[i];
                      final selected = ep == current;
                      final ms = latencies[ep];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: CyberCard(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                          radius: 14,
                          borderColor: selected ? CyberColors.cyan.withValues(alpha: 0.55) : null,
                          onTap: () async {
                            await WarpStorage.setLastGoodEndpoint(ep);
                            if (vpn.config != null) {
                              vpn.config = vpn.config!.withEndpoint(ep);
                            }
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (vpn.isConnected) {
                              await vpn.reconnect();
                            } else {
                              vpn.measurePing();
                            }
                          },
                          child: Row(
                            children: [
                              Icon(selected ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.circle,
                                  color: selected ? CyberColors.cyan : CyberColors.textMuted, size: 18),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(ep, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13)),
                              ),
                              if (ms != null)
                                Text(
                                  ms > 0 ? '${ms}ms' : 'timeout',
                                  style: TextStyle(
                                    color: ms > 0 ? CyberColors.green : CyberColors.red,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
