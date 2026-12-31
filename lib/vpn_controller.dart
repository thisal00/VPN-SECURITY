import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:wireguard_flutter/wireguard_flutter.dart';

import 'warp_api.dart';
import 'warp_config.dart';
import 'warp_storage.dart';

enum VpnState { disconnected, registering, connecting, connected, disconnecting, error }

class LogEntry {
  final DateTime time;
  final String message;
  final LogLevel level;
  LogEntry(this.message, this.level) : time = DateTime.now();
}

enum LogLevel { info, success, warn, error }

/// Single source of truth for the VPN tunnel.
///
/// Supports Cloudflare WARP (auto-registered Curve25519 keys, multi-port
/// failover, DPI bypass fallback) and custom WireGuard `.conf` profiles,
/// per-app split tunneling, Quick Settings Tile control, and seamless
/// network-switch recovery.
class VpnController extends ChangeNotifier {
  VpnController._();
  static final VpnController instance = VpnController._();

  static const _channel = MethodChannel('billion.group.wireguard_flutter/wgcontrol');
  static const _native = MethodChannel('com.warpshield.vpn/native');
  final _wg = WireGuardFlutter.instance;

  VpnState state = VpnState.disconnected;
  WarpConfig? config;
  bool initialized = false;
  String? lastError;
  bool userManuallyDisconnected = false;

  DateTime? connectedAt;
  int lastHandshakeMs = 0;
  double downMbps = 0, upMbps = 0;
  int totalRx = 0, totalTx = 0;
  int pingMs = 0;
  bool pinging = false;
  final List<double> downHistory = List.filled(40, 0, growable: true);
  final List<double> upHistory = List.filled(40, 0, growable: true);

  final List<LogEntry> logs = [];

  Timer? _statsTimer;
  StreamSubscription<VpnStage>? _stageSub;
  int _prevRx = 0, _prevTx = 0;
  DateTime? _prevSample;
  DateTime? _lastRecoveryAt;
  bool _connectCancelled = false;

  bool get isConnected => state == VpnState.connected;
  bool get isBusy =>
      state == VpnState.connecting || state == VpnState.disconnecting || state == VpnState.registering;

  Duration get uptime => connectedAt == null ? Duration.zero : DateTime.now().difference(connectedAt!);

  void log(String msg, [LogLevel level = LogLevel.info]) {
    logs.add(LogEntry(msg, level));
    if (logs.length > 200) logs.removeAt(0);
    debugPrint('[VPN] $msg');
    notifyListeners();
  }

  void _set(VpnState s) {
    state = s;
    notifyListeners();
    _syncTile();
  }

  void _syncTile() {
    try {
      _native.invokeMethod('refreshTile');
    } catch (_) {}
  }

  Future<void> init() async {
    if (initialized) return;
    try {
      _native.setMethodCallHandler((call) async {
        if (call.method == 'onTileToggle') {
          await toggle();
        }
      });

      await _wg.initialize(interfaceName: 'WARP_Tunnel');
      await reloadProfile();

      _stageSub = _wg.vpnStageSnapshot.listen(_onNativeStage, onError: (_) {});
      await _wg.refreshStage();
      final stage = await _wg.stage();
      if (stage == VpnStage.connected) {
        connectedAt = DateTime.now();
        _set(VpnState.connected);
        _startStats();
      }
      initialized = true;
      notifyListeners();
      measurePing();

      final pendingTile = await _native.invokeMethod<bool>('consumePendingTileToggle') ?? false;
      if (pendingTile) {
        await toggle();
      }
    } catch (e) {
      lastError = 'Init failed: $e';
      log(lastError!, LogLevel.error);
      initialized = true;
      notifyListeners();
    }
  }

  Future<void> reloadProfile() async {
    if (await WarpStorage.isUsingCustomProfile()) {
      final raw = await WarpStorage.getCustomProfile();
      if (raw != null) {
        try {
          config = WarpConfig.parseWgQuick(raw);
          log('Custom WireGuard profile loaded (${config!.endpoint})');
          notifyListeners();
          return;
        } catch (e) {
          log('Invalid custom profile, falling back to WARP: $e', LogLevel.warn);
        }
      }
    }
    final saved = await WarpStorage.loadKeys();
    if (saved != null) {
      config = WarpConfig.fromMap(saved);
      final last = await WarpStorage.getLastGoodEndpoint();
      if (last != null) config = config!.withEndpoint(last);
      log('WARP identity loaded from encrypted keystore');
    } else {
      config = null;
      log('No WARP identity yet – one will be created on first connect');
    }
    notifyListeners();
  }

  void _onNativeStage(VpnStage stage) {
    if (stage == VpnStage.disconnected && state == VpnState.connected) {
      log('Tunnel stopped by the system', LogLevel.warn);
      _stopStats();
      _set(VpnState.disconnected);
    }
  }

  Future<bool> _ensureIdentity() async {
    if (await WarpStorage.isUsingCustomProfile() && config != null && config!.isCustom && config!.isValid) {
      return true;
    }
    if (config != null && !config!.isCustom && config!.isValid && await WarpStorage.isRegistered()) {
      return true;
    }
    _set(VpnState.registering);
    log('Generating Curve25519 key pair & registering with Cloudflare WARP…');
    final reg = await WarpApi.registerDevice();
    if (!reg.isOk) {
      lastError = 'WARP registration failed: ${reg.error}';
      log(lastError!, LogLevel.error);
      return false;
    }
    await WarpStorage.saveKeys(reg.keys!);
    config = WarpConfig.fromMap(reg.keys!);
    log('Device registered (IPv4 ${config!.ipv4}, endpoint ${config!.endpoint})', LogLevel.success);
    return true;
  }

  Future<bool> _ensurePermission() async {
    try {
      final ok = await _channel.invokeMethod<bool>('requestPermission');
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> toggle() async {
    if (isBusy) {
      if (state == VpnState.connecting || state == VpnState.registering) _connectCancelled = true;
      return;
    }
    if (isConnected) {
      await disconnect();
    } else {
      await connect();
    }
  }

  Future<void> connect({bool auto = false}) async {
    if (isBusy || isConnected) return;
    lastError = null;
    _connectCancelled = false;
    userManuallyDisconnected = false;

    if (!await _ensurePermission()) {
      lastError = 'VPN permission was not granted';
      log(lastError!, LogLevel.error);
      _set(VpnState.error);
      _resetErrorLater();
      return;
    }

    if (!await _ensureIdentity()) {
      _set(VpnState.error);
      _resetErrorLater();
      return;
    }

    _set(VpnState.connecting);
    final dnsMode = await WarpStorage.getDnsMode();
    final excludedApps = await WarpStorage.getExcludedApps();
    if (excludedApps.isNotEmpty) {
      log('Split tunneling active: bypassing ${excludedApps.length} app(s)');
    }

    final isCustom = config!.isCustom;
    final attempts = <(String ep, bool dpiBypass)>[
      if (isCustom)
        (config!.endpoint, false)
      else ...[
        for (final ep in <String>[
          config!.endpoint,
          ...WarpConfig.failoverEndpoints.where((e) => e != config!.endpoint),
        ])
          (ep, false),
        for (final ep in <String>[
          config!.endpoint,
          ...WarpConfig.failoverEndpoints.where((e) => e != config!.endpoint),
        ].take(4))
          (ep, true),
      ]
    ];

    for (final attempt in attempts) {
      if (_connectCancelled) break;
      final ep = attempt.$1;
      final dpi = attempt.$2;
      final cfg = isCustom ? config! : config!.withEndpoint(ep);
      log(dpi ? 'Trying $ep (DPI junk-packet mode)…' : 'Trying $ep …');

      try {
        await _wg.startVpn(
          serverAddress: ep,
          wgQuickConfig: cfg.generateWgQuickConfig(
            dnsMode: dnsMode,
            dpiBypass: dpi,
            excludedApps: excludedApps,
          ),
          providerBundleIdentifier: 'com.warpshield.vpn.WireGuardExtension',
        );
      } catch (e) {
        log('Tunnel start failed on $ep: ${_short(e)}', LogLevel.warn);
        try {
          await _wg.stopVpn();
        } catch (_) {}
        await Future.delayed(const Duration(milliseconds: 250));
        continue;
      }

      unawaited(_nudgeTunnelTraffic());

      final hs = await _waitForHandshake(const Duration(seconds: 6));
      if (hs > 0) {
        config = cfg;
        if (!isCustom) await WarpStorage.setLastGoodEndpoint(ep);
        lastHandshakeMs = hs;
        connectedAt = DateTime.now();
        log('Handshake confirmed via $ep', LogLevel.success);
        _set(VpnState.connected);
        _startStats();
        if (!isCustom) unawaited(_verifyWarpTrace());
        measurePing();
        return;
      }

      log('No handshake response from $ep', LogLevel.warn);
      try {
        await _wg.stopVpn();
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 250));
    }

    try {
      await _wg.stopVpn();
    } catch (_) {}
    if (_connectCancelled) {
      log('Connection cancelled');
      _set(VpnState.disconnected);
      return;
    }
    lastError = 'No WireGuard handshake received. Check internet or try another network (ISP may block UDP).';
    log(lastError!, LogLevel.error);
    _set(VpnState.error);
    _resetErrorLater();
  }

  /// Checks tunnel health after a Wi-Fi <-> Cellular transition and re-handshakes
  /// if packets stop flowing.
  Future<void> recoverOnNetworkSwitch() async {
    await measurePing();
    if (!isConnected || isBusy) return;
    final now = DateTime.now();
    if (_lastRecoveryAt != null && now.difference(_lastRecoveryAt!).inSeconds < 15) return;

    if (pingMs < 0) {
      _lastRecoveryAt = now;
      log('Network interface changed and edge probe failed — recovering tunnel…', LogLevel.warn);
      await reconnect();
    }
  }

  Future<void> _nudgeTunnelTraffic() async {
    await Future.delayed(const Duration(milliseconds: 350));
    try {
      final s = await Socket.connect('1.1.1.1', 443, timeout: const Duration(seconds: 4));
      s.destroy();
    } catch (_) {}
  }

  Future<void> _verifyWarpTrace() async {
    try {
      final res = await http
          .get(Uri.parse('https://1.1.1.1/cdn-cgi/trace'))
          .timeout(const Duration(seconds: 5));
      if (res.statusCode == 200) {
        String warp = '', colo = '';
        for (final line in res.body.split('\n')) {
          if (line.startsWith('warp=')) warp = line.substring(5).trim();
          if (line.startsWith('colo=')) colo = line.substring(5).trim();
        }
        if (warp.isNotEmpty) {
          log(
            'Cloudflare Trace: warp=$warp${colo.isNotEmpty ? ' • edge=$colo' : ''}',
            warp == 'on' || warp == 'plus' ? LogLevel.success : LogLevel.warn,
          );
        }
      }
    } catch (_) {}
  }

  Future<int> _waitForHandshake(Duration timeout) async {
    final end = DateTime.now().add(timeout);
    bool reNudged = false;
    while (DateTime.now().isBefore(end)) {
      if (_connectCancelled) return 0;
      await Future.delayed(const Duration(milliseconds: 450));
      final s = await _tunnelStats();
      final hs = (s['handshake'] as num?)?.toInt() ?? 0;
      final rx = (s['rx'] as num?)?.toInt() ?? 0;
      if (hs > 0) return hs;
      if (rx > 0) return DateTime.now().millisecondsSinceEpoch;
      if (!reNudged && DateTime.now().difference(end).inMilliseconds > -3000) {
        reNudged = true;
        unawaited(_nudgeTunnelTraffic());
      }
    }
    return 0;
  }

  Future<Map<dynamic, dynamic>> _tunnelStats() async {
    try {
      return await _channel.invokeMethod<Map<dynamic, dynamic>>('getTunnelStats') ?? const {};
    } catch (_) {
      return const {};
    }
  }

  Future<void> disconnect() async {
    if (!isConnected && state != VpnState.error) return;
    userManuallyDisconnected = true;
    _set(VpnState.disconnecting);
    try {
      await _wg.stopVpn();
      log('Tunnel disconnected');
    } catch (e) {
      log('Stop failed: ${_short(e)}', LogLevel.warn);
    }
    _stopStats();
    _set(VpnState.disconnected);
    measurePing();
  }

  Future<void> reconnect() async {
    if (!isConnected) return;
    log('Re-connecting to apply new settings…');
    await disconnect();
    await connect();
  }

  Future<void> resetIdentity() async {
    if (isConnected) await disconnect();
    await WarpStorage.clearKeys();
    await WarpStorage.setCustomProfile(null);
    config = null;
    log('WARP identity wiped – a new one is created on next connect', LogLevel.warn);
    notifyListeners();
  }

  void _resetErrorLater() {
    Future.delayed(const Duration(seconds: 4), () {
      if (state == VpnState.error) _set(VpnState.disconnected);
    });
  }

  void _startStats() {
    _stopStats(resetState: false);
    _prevRx = 0;
    _prevTx = 0;
    _prevSample = null;
    totalRx = 0;
    totalTx = 0;
    _statsTimer = Timer.periodic(const Duration(seconds: 1), (_) => _sampleStats());
  }

  Future<void> _sampleStats() async {
    if (!isConnected) return;
    final s = await _tunnelStats();
    if (s['running'] == false) return;
    final rx = (s['rx'] as num?)?.toInt() ?? 0;
    final tx = (s['tx'] as num?)?.toInt() ?? 0;
    lastHandshakeMs = (s['handshake'] as num?)?.toInt() ?? lastHandshakeMs;
    final now = DateTime.now();
    if (_prevSample != null && rx >= _prevRx && tx >= _prevTx) {
      final secs = now.difference(_prevSample!).inMilliseconds / 1000.0;
      if (secs > 0) {
        downMbps = (rx - _prevRx) * 8 / 1e6 / secs;
        upMbps = (tx - _prevTx) * 8 / 1e6 / secs;
      }
    }
    _prevRx = rx;
    _prevTx = tx;
    _prevSample = now;
    totalRx = rx;
    totalTx = tx;
    downHistory
      ..removeAt(0)
      ..add(downMbps);
    upHistory
      ..removeAt(0)
      ..add(upMbps);
    notifyListeners();
  }

  void _stopStats({bool resetState = true}) {
    _statsTimer?.cancel();
    _statsTimer = null;
    if (resetState) {
      downMbps = 0;
      upMbps = 0;
      connectedAt = null;
      for (int i = 0; i < downHistory.length; i++) {
        downHistory[i] = 0;
        upHistory[i] = 0;
      }
    }
  }

  Future<void> measurePing() async {
    if (pinging) return;
    pinging = true;
    notifyListeners();
    final host = isConnected ? '1.1.1.1' : (config?.endpointHost ?? '162.159.192.1');
    try {
      final sw = Stopwatch()..start();
      final socket = await Socket.connect(host, 443, timeout: const Duration(seconds: 3));
      sw.stop();
      socket.destroy();
      pingMs = sw.elapsedMilliseconds.clamp(1, 9999);
    } catch (_) {
      pingMs = -1;
    }
    pinging = false;
    notifyListeners();
  }

  String _short(Object e) {
    final s = e.toString().replaceAll('PlatformException', '').trim();
    return s.length > 140 ? '${s.substring(0, 140)}…' : s;
  }

  @override
  void dispose() {
    _stageSub?.cancel();
    _stopStats();
    super.dispose();
  }
}
