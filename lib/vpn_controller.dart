import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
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

/// Single source of truth for the VPN tunnel. UI widgets listen to it.
///
/// A connection is only reported as "connected" once a real WireGuard
/// handshake with Cloudflare has been observed (latest-handshake timestamp
/// from the native backend). If no handshake arrives the next endpoint/port is
/// tried automatically.
class VpnController extends ChangeNotifier {
  VpnController._();
  static final VpnController instance = VpnController._();

  static const _channel = MethodChannel('billion.group.wireguard_flutter/wgcontrol');
  final _wg = WireGuardFlutter.instance;

  VpnState state = VpnState.disconnected;
  WarpConfig? config;
  bool initialized = false;
  String? lastError;
  bool userManuallyDisconnected = false;

  // live stats
  DateTime? connectedAt;
  int lastHandshakeMs = 0;
  double downMbps = 0, upMbps = 0;
  int totalRx = 0, totalTx = 0;
  int pingMs = 0; // 0 = unknown, -1 = failed
  bool pinging = false;
  final List<double> downHistory = List.filled(40, 0, growable: true);
  final List<double> upHistory = List.filled(40, 0, growable: true);

  final List<LogEntry> logs = [];

  Timer? _statsTimer;
  StreamSubscription<VpnStage>? _stageSub;
  int _prevRx = 0, _prevTx = 0;
  DateTime? _prevSample;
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
  }

  Future<void> init() async {
    if (initialized) return;
    try {
      await _wg.initialize(interfaceName: 'WARP_Tunnel');
      final saved = await WarpStorage.loadKeys();
      if (saved != null) {
        config = WarpConfig.fromMap(saved);
        final last = await WarpStorage.getLastGoodEndpoint();
        if (last != null) config = config!.withEndpoint(last);
        log('WARP identity loaded from encrypted keystore');
      } else {
        log('No WARP identity yet – one will be created on first connect');
      }
      _stageSub = _wg.vpnStageSnapshot.listen(_onNativeStage, onError: (_) {});
      // Sync with a tunnel that may already be running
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
    } catch (e) {
      lastError = 'Init failed: $e';
      log(lastError!, LogLevel.error);
      initialized = true;
      notifyListeners();
    }
  }

  void _onNativeStage(VpnStage stage) {
    // Tunnel was torn down outside the app (another VPN app, system settings…)
    if (stage == VpnStage.disconnected && state == VpnState.connected) {
      log('Tunnel stopped by the system', LogLevel.warn);
      _stopStats();
      _set(VpnState.disconnected);
    }
  }

  Future<bool> _ensureIdentity() async {
    if (config != null && config!.isValid && await WarpStorage.isRegistered()) return true;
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
    log('Device registered (IPv4 ${config!.ipv4}${config!.ipv6.isNotEmpty ? ', IPv6 enabled' : ''})',
        LogLevel.success);
    return true;
  }

  Future<bool> _ensurePermission() async {
    try {
      final ok = await _channel.invokeMethod<bool>('requestPermission');
      return ok == true;
    } catch (e) {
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
    final endpoints = <String>[
      config!.endpoint,
      ...WarpConfig.failoverEndpoints.where((e) => e != config!.endpoint),
    ];

    for (final ep in endpoints) {
      if (_connectCancelled) break;
      final cfg = config!.withEndpoint(ep);
      log('Trying $ep …');
      try {
        await _wg.startVpn(
          serverAddress: ep,
          wgQuickConfig: cfg.generateWgQuickConfig(dnsMode: dnsMode),
          providerBundleIdentifier: 'com.warpshield.vpn.WireGuardExtension',
        );
      } catch (e) {
        log('Tunnel start failed on $ep: ${_short(e)}', LogLevel.warn);
        continue;
      }

      final hs = await _waitForHandshake(const Duration(seconds: 6));
      if (hs > 0) {
        config = cfg;
        await WarpStorage.setLastGoodEndpoint(ep);
        lastHandshakeMs = hs;
        connectedAt = DateTime.now();
        log('Handshake confirmed with Cloudflare via $ep', LogLevel.success);
        _set(VpnState.connected);
        _startStats();
        measurePing();
        return;
      }
      log('No handshake from $ep (port blocked?)', LogLevel.warn);
      try {
        await _wg.stopVpn();
      } catch (_) {}
    }

    try {
      await _wg.stopVpn();
    } catch (_) {}
    if (_connectCancelled) {
      log('Connection cancelled');
      _set(VpnState.disconnected);
      return;
    }
    lastError = 'Could not reach any Cloudflare endpoint. Your network may block WireGuard (UDP).';
    log(lastError!, LogLevel.error);
    _set(VpnState.error);
    _resetErrorLater();
  }

  Future<int> _waitForHandshake(Duration timeout) async {
    final end = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(end)) {
      if (_connectCancelled) return 0;
      await Future.delayed(const Duration(milliseconds: 400));
      final s = await _tunnelStats();
      final hs = (s['handshake'] as num?)?.toInt() ?? 0;
      if (hs > 0) return hs;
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

  /// Applies new settings (e.g. DNS mode) by reconnecting.
  Future<void> reconnect() async {
    if (!isConnected) return;
    log('Re-connecting to apply new settings…');
    await disconnect();
    await connect();
  }

  Future<void> resetIdentity() async {
    if (isConnected) await disconnect();
    await WarpStorage.clearKeys();
    config = null;
    log('WARP identity wiped – a new one is created on next connect', LogLevel.warn);
  }

  void _resetErrorLater() {
    Future.delayed(const Duration(seconds: 3), () {
      if (state == VpnState.error) _set(VpnState.disconnected);
    });
  }

  // ------------------------------------------------------------------- stats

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

  /// TCP connect time to the Cloudflare edge (real round-trip measurement).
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
    return s.length > 120 ? '${s.substring(0, 120)}…' : s;
  }

  @override
  void dispose() {
    _stageSub?.cancel();
    _stopStats();
    super.dispose();
  }
}
