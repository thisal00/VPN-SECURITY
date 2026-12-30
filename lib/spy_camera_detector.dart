import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:wifi_scan/wifi_scan.dart';

import 'ui/cyber_theme.dart';
import 'wifi_security_service.dart';

class LanCameraHit {
  final String ip;
  final int port;
  final String service;
  final String? banner;
  const LanCameraHit({required this.ip, required this.port, required this.service, this.banner});
}

class DiscoveryHit {
  final String ip;
  final String protocol; // ONVIF | SSDP
  final String summary;
  const DiscoveryHit({required this.ip, required this.protocol, required this.summary});
}

class SpyCameraDetector extends StatefulWidget {
  const SpyCameraDetector({super.key});

  @override
  State<SpyCameraDetector> createState() => _SpyCameraDetectorState();
}

class _SpyCameraDetectorState extends State<SpyCameraDetector> {
  static const _sensorStream = EventChannel('com.warpshield.vpn/sensors');

  int _mode = 0; // 0: Network & RF Scan, 1: EMF Magnetometer, 2: Signal Proximity

  // Mode 0: Network & RF Scan
  bool _isScanning = false;
  bool _hasScanned = false;
  bool _locationDenied = false;
  String _scanStage = '';
  int _scannedHosts = 0;
  List<WiFiAccessPoint> _allWifi = [];
  List<WiFiAccessPoint> _suspiciousWifi = [];
  List<DiscoveryHit> _discoveryHits = [];
  List<LanCameraHit> _lanHits = [];

  // Mode 1: Real Hardware EMF Magnetometer
  StreamSubscription<dynamic>? _sensorSub;
  bool _hasMagSensor = true;
  double _magUt = 0.0;
  double _baselineUt = 48.0;
  bool _baselineCalibrated = false;
  double? _lux;
  final List<FlSpot> _emfHistory = [];
  int _emfIdx = 0;
  DateTime? _lastEmfHaptic;

  // Mode 2: Signal Proximity Tracker ("Hot/Cold" RSSI)
  WiFiAccessPoint? _trackedAp;
  bool _trackingActive = false;
  int? _trackedRssi;
  int? _prevTrackedRssi;
  Timer? _proximityTimer;

  static const _cameraSsidSignatures = [
    'cam', 'ipcam', 'hd-', 'ptz', 'v380', 'blink', 'nest', 'ring',
    'xiaomi', 'hikvision', 'dahua', 'ezviz', 'wyze', 'spy', '720p',
    '1080p', 'tapo', 'reolink', 'yi-', 'arlo', 'eufy', 'imou', 'tuya',
    'lookcam', 'minicam', 'hdwifi', 'esp32', 'ai-thinker',
  ];

  static const _cameraMacOui = {
    'c0:56:e3': 'Hikvision',
    '44:19:b6': 'Hikvision',
    'bc:ad:28': 'Hikvision',
    'b4:a3:82': 'Hikvision',
    '54:c4:15': 'Hikvision',
    '3c:ef:8c': 'Dahua',
    'e0:50:8b': 'Dahua',
    '90:02:a9': 'Dahua',
    'ac:cc:8e': 'Axis Camera',
    '00:40:8c': 'Axis Camera',
    '2c:aa:8e': 'Wyze Labs',
    '7c:78:b2': 'Wyze / IoT',
    'ec:71:db': 'Reolink',
    '24:0a:c4': 'Espressif (ESP32-CAM)',
    '30:ae:a4': 'Espressif (ESP32-CAM)',
    '7c:9e:bd': 'Espressif (ESP32-CAM)',
    'a4:cf:12': 'Espressif (ESP32-CAM)',
    'd8:bf:c0': 'Espressif (ESP32-CAM)',
    '78:11:dc': 'Xiaomi Smart Cam',
    '64:90:c1': 'Xiaomi Smart Cam',
    '50:ec:50': 'Xiaomi Smart Cam',
    '60:01:94': 'Espressif / Tuya',
    '10:d5:61': 'Tuya Smart IoT',
    'd4:9e:3b': 'TP-Link Tapo',
  };

  static const _cameraPorts = <int, String>{
    554: 'RTSP Video Stream',
    8554: 'Alt RTSP Stream',
    8000: 'Hikvision / IP Cam Control',
    37777: 'Dahua DVR / Camera',
    8080: 'HTTP / MJPEG Camera UI',
    1935: 'RTMP Live Video Feed',
  };

  @override
  void initState() {
    super.initState();
  }

  @override
  void dispose() {
    _sensorSub?.cancel();
    _proximityTimer?.cancel();
    super.dispose();
  }

  void _switchMode(int m) {
    HapticFeedback.selectionClick();
    setState(() => _mode = m);
    if (m == 1) {
      _startEmfStream();
    } else {
      _sensorSub?.cancel();
      _sensorSub = null;
    }
    if (m != 2) {
      _stopProximity();
    }
  }

  // ---------------------------------------------------------------- Mode 0: Network & RF

  Future<void> _startScan() async {
    setState(() {
      _isScanning = true;
      _hasScanned = false;
      _locationDenied = false;
      _suspiciousWifi = [];
      _discoveryHits = [];
      _lanHits = [];
      _scannedHosts = 0;
      _scanStage = 'Scanning nearby Wi-Fi camera SSIDs & MAC OUIs…';
    });

    var loc = await Permission.locationWhenInUse.status;
    if (!loc.isGranted) loc = await Permission.locationWhenInUse.request();
    final denied = !loc.isGranted;

    List<WiFiAccessPoint> allWifi = [];
    List<WiFiAccessPoint> wifiHits = [];
    if (!denied) {
      allWifi = await WifiSecurityService.scanSurroundingNetworks();
      wifiHits = allWifi.where((ap) {
        final ssidLower = ap.ssid.toLowerCase();
        final oui = ap.bssid.length >= 8 ? ap.bssid.substring(0, 8).toLowerCase() : '';
        return _cameraSsidSignatures.any((sig) => ssidLower.contains(sig)) ||
            _cameraMacOui.containsKey(oui);
      }).toList();
    }

    if (!mounted) return;
    setState(() {
      _locationDenied = denied;
      _allWifi = allWifi;
      _suspiciousWifi = wifiHits;
      _scanStage = 'Broadcasting ONVIF & SSDP camera discovery packets…';
    });

    final discHits = await _discoverOnvifAndSsdp();
    if (!mounted) return;

    setState(() {
      _discoveryHits = discHits;
      _scanStage = 'Probing local Wi-Fi subnet for RTSP & IP camera ports…';
    });

    final lanHits = await _scanLocalSubnetForCameras();

    if (mounted) {
      setState(() {
        _isScanning = false;
        _hasScanned = true;
        _lanHits = lanHits;
      });
    }
  }

  /// Sends real UDP multicast probes for ONVIF WS-Discovery (port 3702) and
  /// SSDP/UPnP (port 1900) to catch IP cameras/NVRs on the active LAN.
  Future<List<DiscoveryHit>> _discoverOnvifAndSsdp() async {
    final hits = <DiscoveryHit>[];
    final seen = <String>{};
    RawDatagramSocket? sock;
    try {
      sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      sock.broadcastEnabled = true;

      const onvifProbe =
          '<?xml version="1.0" encoding="UTF-8"?>'
          '<e:Envelope xmlns:e="http://www.w3.org/2003/05/soap-envelope" '
          'xmlns:w="http://schemas.xmlsoap.org/ws/2004/08/addressing" '
          'xmlns:d="http://schemas.xmlsoap.org/ws/2005/04/discovery" '
          'xmlns:dn="http://www.onvif.org/ver10/network/wsdl">'
          '<e:Header><w:MessageID>uuid:11111111-2222-3333-4444-555555555555</w:MessageID>'
          '<w:To>urn:schemas-xmlsoap-org:ws:2005:04:discovery</w:To>'
          '<w:Action>http://schemas.xmlsoap.org/ws/2005/04/discovery/Probe</w:Action></e:Header>'
          '<e:Body><d:Probe><d:Types>dn:NetworkVideoTransmitter</d:Types></d:Probe></e:Body>'
          '</e:Envelope>';

      const ssdpProbe =
          'M-SEARCH * HTTP/1.1\r\n'
          'HOST: 239.255.255.250:1900\r\n'
          'MAN: "ssdp:discover"\r\n'
          'MX: 2\r\n'
          'ST: ssdp:all\r\n\r\n';

      sock.send(utf8.encode(onvifProbe), InternetAddress('239.255.255.250'), 3702);
      sock.send(utf8.encode(ssdpProbe), InternetAddress('239.255.255.250'), 1900);

      final sub = sock.listen((ev) {
        if (ev != RawSocketEvent.read) return;
        final dg = sock?.receive();
        if (dg == null) return;
        final ip = dg.address.address;
        final body = utf8.decode(dg.data, allowMalformed: true);
        final lower = body.toLowerCase();

        final isOnvif = lower.contains('onvif') || lower.contains('networkvideotransmitter') || lower.contains('xaddrs');
        final isCameraSsdp = _cameraSsidSignatures.any((k) => lower.contains(k)) ||
            lower.contains('camera') ||
            lower.contains('nvr') ||
            lower.contains('dvr') ||
            lower.contains('rtsp');

        if (isOnvif && seen.add('ONVIF:$ip')) {
          final xaddr = RegExp(r'https?://[^\s<"]+').firstMatch(body)?.group(0) ?? 'ONVIF Camera Endpoint';
          hits.add(DiscoveryHit(ip: ip, protocol: 'ONVIF', summary: xaddr));
        } else if (isCameraSsdp && seen.add('SSDP:$ip')) {
          final srv = RegExp(r'SERVER:\s*([^\r\n]+)', caseSensitive: false).firstMatch(body)?.group(1) ?? 'UPnP Camera/Media';
          hits.add(DiscoveryHit(ip: ip, protocol: 'SSDP', summary: srv.trim()));
        }
      });

      await Future.delayed(const Duration(milliseconds: 1800));
      await sub.cancel();
    } catch (_) {
    } finally {
      sock?.close();
    }
    return hits;
  }

  Future<List<LanCameraHit>> _scanLocalSubnetForCameras() async {
    final hits = <LanCameraHit>[];
    String? ip;
    try {
      ip = await NetworkInfo().getWifiIP();
    } catch (_) {}
    if (ip == null || ip.isEmpty) return hits;

    final parts = ip.split('.');
    if (parts.length != 4) return hits;
    final isPrivateLan = (parts[0] == '192' && parts[1] == '168') || parts[0] == '10';
    if (!isPrivateLan) return hits;

    final prefix = '${parts[0]}.${parts[1]}.${parts[2]}';
    final myHost = int.tryParse(parts[3]) ?? -1;

    const batchSize = 32;
    for (int start = 1; start <= 254; start += batchSize) {
      if (!mounted) break;
      final end = (start + batchSize - 1).clamp(1, 254);
      final futures = <Future<void>>[];
      for (int h = start; h <= end; h++) {
        if (h == myHost) continue;
        futures.add(_probeHost('$prefix.$h', hits));
      }
      await Future.wait(futures);
      if (mounted) setState(() => _scannedHosts = end);
    }
    return hits;
  }

  Future<void> _probeHost(String ip, List<LanCameraHit> hits) async {
    for (final entry in _cameraPorts.entries) {
      try {
        final socket = await Socket.connect(ip, entry.key, timeout: const Duration(milliseconds: 240));
        String? banner;
        if (entry.key == 554 || entry.key == 8554) {
          socket.write('OPTIONS rtsp://$ip:${entry.key}/ RTSP/1.0\r\nCSeq: 1\r\n\r\n');
          await socket.flush().timeout(const Duration(milliseconds: 200));
          final chunk = await socket.first.timeout(const Duration(milliseconds: 260), onTimeout: () => Uint8List(0));
          if (chunk.isNotEmpty) {
            final txt = utf8.decode(chunk, allowMalformed: true).split('\n').first.trim();
            if (txt.isNotEmpty) banner = txt;
          }
        }
        socket.destroy();
        hits.add(LanCameraHit(ip: ip, port: entry.key, service: entry.value, banner: banner));
        return;
      } catch (_) {}
    }
  }

  // ---------------------------------------------------------------- Mode 1: EMF Magnetometer

  void _startEmfStream() {
    if (_sensorSub != null) return;
    _sensorSub = _sensorStream.receiveBroadcastStream().listen((event) {
      if (!mounted || event is! Map) return;
      final mag = (event['magUt'] as num?)?.toDouble();
      final lux = (event['lux'] as num?)?.toDouble();
      final hasMag = event['hasMag'] == true;

      setState(() {
        _hasMagSensor = hasMag;
        if (lux != null) _lux = lux;
        if (mag != null) {
          _magUt = mag;
          if (!_baselineCalibrated && _emfHistory.length == 5) {
            _baselineUt = _emfHistory.map((e) => e.y).reduce((a, b) => a + b) / _emfHistory.length;
            _baselineCalibrated = true;
          }
          _emfHistory.add(FlSpot(_emfIdx.toDouble(), mag));
          _emfIdx++;
          if (_emfHistory.length > 45) _emfHistory.removeAt(0);
        }
      });

      if (mag != null && (mag - _baselineUt) > 35.0) {
        final now = DateTime.now();
        if (_lastEmfHaptic == null || now.difference(_lastEmfHaptic!).inMilliseconds > 800) {
          _lastEmfHaptic = now;
          HapticFeedback.mediumImpact();
        }
      }
    }, onError: (_) {});
  }

  void _calibrateBaseline() {
    if (_magUt <= 0) return;
    HapticFeedback.lightImpact();
    setState(() {
      _baselineUt = _magUt;
      _baselineCalibrated = true;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Room EMF baseline calibrated at ${_baselineUt.toStringAsFixed(1)} µT')),
    );
  }

  // ---------------------------------------------------------------- Mode 2: Signal Proximity

  void _startProximityFor(WiFiAccessPoint ap) {
    _proximityTimer?.cancel();
    setState(() {
      _mode = 2;
      _trackedAp = ap;
      _trackedRssi = ap.level;
      _prevTrackedRssi = ap.level;
      _trackingActive = true;
    });
    _sensorSub?.cancel();
    _sensorSub = null;

    _proximityTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (!mounted || !_trackingActive || _trackedAp == null) return;
      final list = await WifiSecurityService.scanSurroundingNetworks();
      final match = list.where((e) => e.bssid == _trackedAp!.bssid || (e.ssid.isNotEmpty && e.ssid == _trackedAp!.ssid)).firstOrNull;
      if (match != null && mounted) {
        setState(() {
          _prevTrackedRssi = _trackedRssi;
          _trackedRssi = match.level;
          _trackedAp = match;
        });
      }
    });
  }

  void _stopProximity() {
    _proximityTimer?.cancel();
    _proximityTimer = null;
    if (mounted) setState(() => _trackingActive = false);
  }

  // ---------------------------------------------------------------- UI

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: Column(
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 10, 20, 8),
              child: CyberScreenHeader(
                title: 'Spy Cam Radar',
                subtitle: 'Multi-layer RF, ONVIF, LAN & EMF detector',
                icon: CupertinoIcons.video_camera,
                accent: CyberColors.red,
              ),
            ),
            _buildModeTabs(),
            Expanded(
              child: switch (_mode) {
                0 => _buildNetworkScanView(),
                1 => _buildEmfView(),
                _ => _buildProximityView(),
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildModeTabs() {
    final modes = [
      ('RF & LAN', CupertinoIcons.wifi),
      ('EMF Sensor', CupertinoIcons.waveform_path_ecg),
      ('Signal Track', CupertinoIcons.scope),
    ];
    return Container(
      margin: const EdgeInsets.fromLTRB(20, 4, 20, 8),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Row(
        children: List.generate(modes.length, (i) {
          final active = _mode == i;
          return Expanded(
            child: GestureDetector(
              onTap: () => _switchMode(i),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  color: active ? CyberColors.red.withValues(alpha: 0.2) : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  border: active ? Border.all(color: CyberColors.red.withValues(alpha: 0.5)) : null,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(modes[i].$2, size: 13, color: active ? CyberColors.red : CyberColors.textSecondary),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        modes[i].$1,
                        style: TextStyle(
                          color: active ? Colors.white : CyberColors.textSecondary,
                          fontSize: 11,
                          fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }),
      ),
    );
  }

  Widget _buildNetworkScanView() {
    final totalHits = _suspiciousWifi.length + _discoveryHits.length + _lanHits.length;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 100),
      child: Column(
        children: [
          _buildRadarButton(),
          const SizedBox(height: 22),
          if (_locationDenied)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: CyberCard(
                borderColor: CyberColors.amber.withValues(alpha: 0.35),
                backgroundColor: CyberColors.amber.withValues(alpha: 0.08),
                child: Row(
                  children: [
                    const Icon(CupertinoIcons.location_slash_fill, color: CyberColors.amber, size: 20),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'Location denied — Wi-Fi AP matching skipped (ONVIF, SSDP & LAN scan still active).',
                        style: TextStyle(color: Colors.white70, fontSize: 11),
                      ),
                    ),
                    TextButton(
                      onPressed: openAppSettings,
                      child: const Text('Settings', style: TextStyle(color: CyberColors.amber, fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
              ),
            ),
          if (!_isScanning && !_hasScanned)
            _buildStartInfo()
          else if (_isScanning)
            _buildScanningInfo()
          else
            _buildResults(totalHits),
        ],
      ),
    );
  }

  Widget _buildRadarButton() {
    return GestureDetector(
      onTap: _isScanning ? null : _startScan,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (_isScanning)
            Container(
              width: 220,
              height: 220,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: CyberColors.red.withValues(alpha: 0.38), width: 2),
              ),
            )
                .animate(onPlay: (c) => c.repeat())
                .scale(begin: const Offset(0.55, 0.55), end: const Offset(1.15, 1.15), duration: 1600.ms)
                .fadeOut(duration: 1600.ms),
          Container(
            width: 136,
            height: 136,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: _isScanning
                    ? [const Color(0xFFE11D48), const Color(0xFF881337)]
                    : [CyberColors.surfaceRaised, CyberColors.surface],
              ),
              boxShadow: [
                BoxShadow(
                  color: _isScanning ? CyberColors.red.withValues(alpha: 0.45) : Colors.black54,
                  blurRadius: 24,
                  spreadRadius: 2,
                ),
              ],
              border: Border.all(color: _isScanning ? CyberColors.red : Colors.white24, width: 2),
            ),
            child: Center(
              child: Icon(
                _isScanning ? CupertinoIcons.waveform_path : CupertinoIcons.search,
                size: 44,
                color: _isScanning ? Colors.white : CyberColors.textSecondary,
              ).animate(target: _isScanning ? 1 : 0).shimmer(duration: 1.seconds),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStartInfo() {
    return Column(
      children: [
        const Text('TAP RADAR TO SCAN',
            style: TextStyle(color: CyberColors.textSecondary, fontSize: 13, fontWeight: FontWeight.w800, letterSpacing: 1.8)),
        const SizedBox(height: 14),
        CyberCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: const [
              Text('4-Layer Covert Device Detection', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 13)),
              SizedBox(height: 8),
              Text(
                '1. Wi-Fi Signatures & 24+ Camera Vendor MAC OUIs\n'
                '2. ONVIF WS-Discovery & SSDP Multicast Camera Probe\n'
                '3. LAN Subnet RTSP (554) / Hikvision (8000) / Dahua (37777)\n'
                '4. Live EMF Magnetometer & RSSI Proximity Tracker (tabs above)',
                style: TextStyle(color: CyberColors.textSecondary, fontSize: 12, height: 1.55),
              ),
            ],
          ),
        ),
      ],
    ).animate().fadeIn();
  }

  Widget _buildScanningInfo() {
    return Column(
      children: [
        const Text('DEEP SCANNING ROOM & LAN…',
            style: TextStyle(color: CyberColors.red, fontSize: 13, fontWeight: FontWeight.w800, letterSpacing: 1.5)),
        const SizedBox(height: 8),
        Text(
          _scannedHosts > 0 ? '$_scanStage ($_scannedHosts/254 hosts)' : _scanStage,
          style: const TextStyle(color: CyberColors.textSecondary, fontSize: 12),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  Widget _buildResults(int totalHits) {
    if (totalHits == 0) {
      return Column(
        children: [
          CyberCard(
            borderColor: CyberColors.green.withValues(alpha: 0.35),
            backgroundColor: CyberColors.green.withValues(alpha: 0.08),
            child: Column(
              children: [
                const Icon(CupertinoIcons.checkmark_shield_fill, color: CyberColors.green, size: 42),
                const SizedBox(height: 10),
                const Text('NO NETWORK CAMERAS FOUND', style: TextStyle(color: CyberColors.green, fontWeight: FontWeight.w800, fontSize: 14)),
                const SizedBox(height: 6),
                const Text(
                  'No matching Wi-Fi camera APs, ONVIF/SSDP responders, or open RTSP/NVR ports detected. Use the EMF Sensor tab to sweep walls/mirrors for offline pinhole cameras.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white70, fontSize: 12, height: 1.45),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () => _switchMode(1),
                  icon: const Icon(CupertinoIcons.waveform_path_ecg, size: 16),
                  label: const Text('Switch to EMF Sensor'),
                  style: OutlinedButton.styleFrom(foregroundColor: CyberColors.cyan, side: BorderSide(color: CyberColors.cyan.withValues(alpha: 0.5))),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          TextButton.icon(
            onPressed: _startScan,
            icon: const Icon(CupertinoIcons.refresh, color: CyberColors.cyan),
            label: const Text('Scan Again', style: TextStyle(color: CyberColors.cyan, fontWeight: FontWeight.bold)),
          ),
        ],
      ).animate().fadeIn();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CyberCard(
          borderColor: CyberColors.red.withValues(alpha: 0.45),
          backgroundColor: CyberColors.red.withValues(alpha: 0.10),
          child: Row(
            children: [
              const Icon(CupertinoIcons.exclamationmark_triangle_fill, color: CyberColors.red, size: 26),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '$totalHits camera / streaming target${totalHits == 1 ? '' : 's'} detected',
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 14),
                ),
              ),
            ],
          ),
        ),
        if (_discoveryHits.isNotEmpty) ...[
          const SizedBox(height: 16),
          const CyberSectionHeader(title: 'ONVIF / SSDP Broadcast Responders'),
          const SizedBox(height: 8),
          ..._discoveryHits.map((d) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: CyberCard(
                  padding: const EdgeInsets.all(14),
                  radius: 16,
                  child: Row(
                    children: [
                      const Icon(CupertinoIcons.antenna_radiowaves_left_right, color: CyberColors.red, size: 20),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(d.ip, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 14)),
                            Text(d.summary, style: const TextStyle(color: CyberColors.textSecondary, fontSize: 11), overflow: TextOverflow.ellipsis),
                          ],
                        ),
                      ),
                      CyberBadge(label: d.protocol, color: CyberColors.red),
                    ],
                  ),
                ),
              )),
        ],
        if (_lanHits.isNotEmpty) ...[
          const SizedBox(height: 16),
          const CyberSectionHeader(title: 'Open LAN Camera / RTSP Ports'),
          const SizedBox(height: 8),
          ..._lanHits.map((hit) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: CyberCard(
                  padding: const EdgeInsets.all(14),
                  radius: 16,
                  child: Row(
                    children: [
                      const Icon(CupertinoIcons.videocam_fill, color: CyberColors.red, size: 20),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('${hit.ip}:${hit.port}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 14)),
                            Text(hit.banner != null ? '${hit.service} • ${hit.banner}' : hit.service,
                                style: const TextStyle(color: CyberColors.textSecondary, fontSize: 11), overflow: TextOverflow.ellipsis),
                          ],
                        ),
                      ),
                      const CyberBadge(label: 'LAN CAM', color: CyberColors.red),
                    ],
                  ),
                ),
              )),
        ],
        if (_suspiciousWifi.isNotEmpty) ...[
          const SizedBox(height: 16),
          const CyberSectionHeader(title: 'Suspicious Wi-Fi Broadcasts'),
          const SizedBox(height: 8),
          ..._suspiciousWifi.map((ap) {
            final oui = ap.bssid.length >= 8 ? ap.bssid.substring(0, 8).toLowerCase() : '';
            final vendor = _cameraMacOui[oui];
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: CyberCard(
                padding: const EdgeInsets.all(14),
                radius: 16,
                onTap: () => _startProximityFor(ap),
                child: Row(
                  children: [
                    const Icon(CupertinoIcons.camera_fill, color: CyberColors.red, size: 20),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(ap.ssid.isNotEmpty ? ap.ssid : 'Hidden SSID',
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 14)),
                          Text('MAC ${ap.bssid}${vendor != null ? ' • $vendor' : ''} • ${ap.level} dBm',
                              style: const TextStyle(color: CyberColors.textSecondary, fontSize: 11)),
                        ],
                      ),
                    ),
                    const CyberBadge(label: 'TRACK', color: CyberColors.cyan),
                  ],
                ),
              ),
            );
          }),
        ],
        const SizedBox(height: 14),
        Center(
          child: TextButton.icon(
            onPressed: _startScan,
            icon: const Icon(CupertinoIcons.refresh, color: CyberColors.cyan),
            label: const Text('Scan Again', style: TextStyle(color: CyberColors.cyan, fontWeight: FontWeight.bold)),
          ),
        ),
      ],
    ).animate().fadeIn();
  }

  // ---------------------------------------------------------------- Mode 1 UI: EMF

  Widget _buildEmfView() {
    if (!_hasMagSensor) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: CyberCard(
            child: const Text(
              'This device does not expose a hardware magnetometer sensor.',
              style: TextStyle(color: CyberColors.textSecondary, fontSize: 13),
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }

    final delta = (_magUt - _baselineUt).abs();
    final isSpike = delta > 35.0;
    final isElevated = delta > 15.0;
    final col = isSpike ? CyberColors.red : (isElevated ? CyberColors.amber : CyberColors.green);
    final label = isSpike ? 'MAGNETIC ANOMALY DETECTED' : (isElevated ? 'ELEVATED EMF FIELD' : 'NORMAL AMBIENT FIELD');

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 100),
      child: Column(
        children: [
          CyberCard(
            borderColor: col.withValues(alpha: 0.4),
            glow: isSpike,
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('HARDWARE MAGNETOMETER',
                        style: TextStyle(color: CyberColors.textMuted, fontSize: 10, fontWeight: FontWeight.w800, letterSpacing: 1.2)),
                    CyberBadge(label: label, color: col),
                  ],
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(_magUt.toStringAsFixed(1), style: TextStyle(color: col, fontSize: 48, fontWeight: FontWeight.w900)),
                    const SizedBox(width: 6),
                    const Text('µT', style: TextStyle(color: CyberColors.textSecondary, fontSize: 16, fontWeight: FontWeight.w700)),
                  ],
                ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: (_magUt / 140.0).clamp(0.0, 1.0),
                    backgroundColor: Colors.white10,
                    valueColor: AlwaysStoppedAnimation<Color>(col),
                    minHeight: 8,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Baseline: ${_baselineUt.toStringAsFixed(1)} µT',
                        style: const TextStyle(color: CyberColors.textSecondary, fontSize: 11)),
                    Text('Delta: +${delta.toStringAsFixed(1)} µT',
                        style: TextStyle(color: col, fontSize: 11, fontWeight: FontWeight.w700)),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          CyberCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('LIVE EMF WAVEFORM (µT)',
                    style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w800)),
                const SizedBox(height: 14),
                SizedBox(
                  height: 120,
                  child: _emfHistory.length < 2
                      ? const Center(child: Text('Reading magnetometer…', style: TextStyle(color: CyberColors.textMuted, fontSize: 12)))
                      : LineChart(
                          LineChartData(
                            gridData: const FlGridData(show: false),
                            titlesData: const FlTitlesData(show: false),
                            borderData: FlBorderData(show: false),
                            minY: 0,
                            maxY: 160,
                            lineBarsData: [
                              LineChartBarData(
                                spots: _emfHistory,
                                isCurved: true,
                                color: col,
                                barWidth: 2.4,
                                dotData: const FlDotData(show: false),
                                belowBarData: BarAreaData(show: true, color: col.withValues(alpha: 0.14)),
                              ),
                            ],
                          ),
                        ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _calibrateBaseline,
                  icon: const Icon(CupertinoIcons.tuningfork, size: 16),
                  label: const Text('Calibrate Room Baseline', style: TextStyle(fontWeight: FontWeight.w700)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: CyberColors.cyan,
                    foregroundColor: Colors.black,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          CyberCard(
            child: Row(
              children: [
                const Icon(CupertinoIcons.lightbulb, color: CyberColors.amber, size: 20),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Move the back/top edge of your phone slowly within 5 cm of smoke detectors, mirrors, clocks, and wall outlets.${_lux != null ? ' Ambient light: ${_lux!.toStringAsFixed(0)} lux.' : ''}',
                    style: const TextStyle(color: CyberColors.textSecondary, fontSize: 11, height: 1.45),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- Mode 2 UI: Proximity

  Widget _buildProximityView() {
    if (_trackedAp == null) {
      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 100),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CyberCard(
              child: Column(
                children: [
                  const Icon(CupertinoIcons.scope, color: CyberColors.cyan, size: 34),
                  const SizedBox(height: 10),
                  const Text('Walk-Around Signal Proximity Finder',
                      style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 6),
                  const Text(
                    'Pick a suspicious AP below (or scan first) to track its live RSSI dBm as you walk closer to the hidden transmitter.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: CyberColors.textSecondary, fontSize: 12),
                  ),
                  const SizedBox(height: 12),
                  ElevatedButton(
                    onPressed: () async {
                      final list = await WifiSecurityService.scanSurroundingNetworks();
                      if (mounted) setState(() => _allWifi = list);
                    },
                    style: ElevatedButton.styleFrom(backgroundColor: CyberColors.cyan, foregroundColor: Colors.black),
                    child: const Text('Load Nearby Signals', style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
                ],
              ),
            ),
            if (_allWifi.isNotEmpty) ...[
              const SizedBox(height: 16),
              const CyberSectionHeader(title: 'Select Target Signal'),
              const SizedBox(height: 8),
              ..._allWifi.take(10).map((ap) => Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: CyberCard(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                      radius: 14,
                      onTap: () => _startProximityFor(ap),
                      child: Row(
                        children: [
                          const Icon(CupertinoIcons.wifi, color: CyberColors.cyan, size: 17),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(ap.ssid.isNotEmpty ? ap.ssid : 'Hidden (${ap.bssid})',
                                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13),
                                overflow: TextOverflow.ellipsis),
                          ),
                          Text('${ap.level} dBm', style: const TextStyle(color: CyberColors.textSecondary, fontSize: 12)),
                        ],
                      ),
                    ),
                  )),
            ],
          ],
        ),
      );
    }

    final rssi = _trackedRssi ?? _trackedAp!.level;
    final prev = _prevTrackedRssi ?? rssi;
    final diff = rssi - prev;
    final strength = ((rssi + 100) / 70.0).clamp(0.05, 1.0);
    final col = rssi >= -50 ? CyberColors.red : (rssi >= -70 ? CyberColors.amber : CyberColors.cyan);
    final trendText = diff > 1 ? 'GETTING CLOSER (HOTTER)' : (diff < -1 ? 'MOVING AWAY (COLDER)' : 'HOLDING STEADY');

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 100),
      child: Column(
        children: [
          CyberCard(
            borderColor: col.withValues(alpha: 0.4),
            glow: true,
            child: Column(
              children: [
                CyberBadge(label: trendText, color: col),
                const SizedBox(height: 14),
                Text(
                  _trackedAp!.ssid.isNotEmpty ? _trackedAp!.ssid : 'Hidden SSID',
                  style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800),
                ),
                Text(_trackedAp!.bssid, style: const TextStyle(color: CyberColors.textSecondary, fontSize: 11)),
                const SizedBox(height: 20),
                Text('$rssi dBm', style: TextStyle(color: col, fontSize: 44, fontWeight: FontWeight.w900)),
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: LinearProgressIndicator(
                    value: strength,
                    minHeight: 12,
                    backgroundColor: Colors.white10,
                    valueColor: AlwaysStoppedAnimation<Color>(col),
                  ),
                ),
                const SizedBox(height: 10),
                Text('Signal Intensity: ${(strength * 100).toStringAsFixed(0)}%',
                    style: const TextStyle(color: CyberColors.textSecondary, fontSize: 12)),
              ],
            ),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: () {
              _stopProximity();
              setState(() => _trackedAp = null);
            },
            icon: const Icon(CupertinoIcons.xmark, size: 16),
            label: const Text('Choose Another Target'),
            style: OutlinedButton.styleFrom(foregroundColor: Colors.white70, side: const BorderSide(color: Colors.white24)),
          ),
        ],
      ),
    );
  }
}
