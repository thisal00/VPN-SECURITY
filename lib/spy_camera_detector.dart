import 'dart:async';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:wifi_scan/wifi_scan.dart';

import 'ui/cyber_theme.dart';
import 'warp_storage.dart';
import 'wifi_security_service.dart';

class LanDeviceInfo {
  final String ip;
  final String? mac;
  final String? vendor;
  final String? hostname;
  final List<int> ports;
  final List<String> banners;
  final List<String> tags;
  final bool isSuspectedCamera;
  final String reason;

  const LanDeviceInfo({
    required this.ip,
    this.mac,
    this.vendor,
    this.hostname,
    required this.ports,
    required this.banners,
    required this.tags,
    required this.isSuspectedCamera,
    required this.reason,
  });
}

class SpyCameraDetector extends StatefulWidget {
  const SpyCameraDetector({super.key});

  @override
  State<SpyCameraDetector> createState() => _SpyCameraDetectorState();
}

class _SpyCameraDetectorState extends State<SpyCameraDetector> {
  static const _native = MethodChannel('com.warpshield.vpn/native');
  static const _sensorStream = EventChannel('com.warpshield.vpn/sensors');

  int _mode = 0; // 0: Network & RF Scan, 1: EMF Magnetometer, 2: Signal Proximity

  // Mode 0
  bool _isScanning = false;
  bool _hasScanned = false;
  bool _locationDenied = false;
  bool _wifiConnected = true;
  String? _scannedSubnet;
  String _scanStage = '';
  List<WiFiAccessPoint> _allWifi = [];
  List<WiFiAccessPoint> _suspiciousWifi = [];
  List<LanDeviceInfo> _cameraLanDevices = [];
  List<LanDeviceInfo> _otherLanDevices = [];
  List<LanDeviceInfo> _trustedLanDevices = [];
  Map<String, String> _trustedMap = {};

  // Mode 1: Hardware EMF Magnetometer
  StreamSubscription<dynamic>? _sensorSub;
  bool _hasMagSensor = true;
  double _magUt = 0.0;
  double _baselineUt = 48.0;
  bool _baselineCalibrated = false;
  double? _lux;
  final List<FlSpot> _emfHistory = [];
  int _emfIdx = 0;
  DateTime? _lastEmfHaptic;

  // Mode 2: Signal Proximity Tracker
  WiFiAccessPoint? _trackedAp;
  bool _trackingActive = false;
  int? _trackedRssi;
  int? _prevTrackedRssi;
  Timer? _proximityTimer;

  static const _cameraSsidSignatures = [
    'cam', 'ipcam', 'hd-', 'ptz', 'v380', 'blink', 'nest', 'ring',
    'xiaomi', 'hikvision', 'hik-', 'dahua', 'ezviz', 'wyze', 'spy', '720p',
    '1080p', 'tapo', 'reolink', 'yi-', 'arlo', 'eufy', 'imou', 'tuya',
    'lookcam', 'minicam', 'hdwifi', 'esp32', 'ai-thinker', 'icsee', 'xmeye',
    'yoosee', 'carecam', 'ycc365', 'srihome', 'camhi', 'cloudcam', 'netcam',
    'smartcam', 'p2p', 'dvr', 'nvr', 'gw_ap', 'mv', 'ipc_',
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
    '50:c7:bf': 'TP-Link IoT',
    'b0:4e:26': 'TP-Link Tapo',
  };

  static const _dedicatedCameraPorts = {554, 8554, 8000, 8899, 34567, 37777, 2020, 8800, 5050, 6668, 1935};

  static const _cameraBannerKeywords = [
    'cam', 'ipcam', 'netcam', 'rtsp', 'onvif', 'hikvision', 'dahua', 'ezviz',
    'tapo', 'reolink', 'v380', 'xmeye', 'netsurveillance', 'dvr', 'nvr',
    'goahead', 'app-webs', 'boa', 'mjpeg', 'webcam', 'surveillance', 'tuya',
  ];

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
    if (m != 2) _stopProximity();
  }

  // ---------------------------------------------------------------- Mode 0: RF + Native Wi-Fi LAN

  Future<void> _startScan() async {
    setState(() {
      _isScanning = true;
      _hasScanned = false;
      _locationDenied = false;
      _wifiConnected = true;
      _scannedSubnet = null;
      _suspiciousWifi = [];
      _cameraLanDevices = [];
      _otherLanDevices = [];
      _trustedLanDevices = [];
      _scanStage = 'Scanning Wi-Fi APs & camera MAC signatures…';
    });

    var loc = await Permission.locationWhenInUse.status;
    if (!loc.isGranted) loc = await Permission.locationWhenInUse.request();
    final denied = !loc.isGranted;

    List<WiFiAccessPoint> allWifi = [];
    List<WiFiAccessPoint> wifiHits = [];
    if (!denied) {
      allWifi = await WifiSecurityService.scanSurroundingNetworks();
      wifiHits = allWifi.where(_isSuspiciousWifiAp).toList();
    }

    if (!mounted) return;
    setState(() {
      _locationDenied = denied;
      _allWifi = allWifi;
      _suspiciousWifi = wifiHits;
      _scanStage = 'Scanning room Wi-Fi LAN (ONVIF, SSDP, Hikvision, Dahua, XMeye, Tuya, RTSP)…';
    });

    final trustedMap = await WarpStorage.getTrustedLanDevices();
    final lanResult = await _runNativeLanScan(trustedMap);
    if (!mounted) return;

    setState(() {
      _isScanning = false;
      _hasScanned = true;
      _trustedMap = trustedMap;
      _wifiConnected = lanResult.$1;
      _scannedSubnet = lanResult.$2;
      _cameraLanDevices = lanResult.$3;
      _otherLanDevices = lanResult.$4;
      _trustedLanDevices = lanResult.$5;
    });
  }

  bool _isSuspiciousWifiAp(WiFiAccessPoint ap) {
    final ssidLower = ap.ssid.toLowerCase();
    final oui = ap.bssid.length >= 8 ? ap.bssid.substring(0, 8).toLowerCase() : '';
    if (_cameraMacOui.containsKey(oui)) return true;
    if (_cameraSsidSignatures.any((sig) => ssidLower.contains(sig))) return true;
    final sec = WifiSecurityService.parseSecurity(ap.capabilities);
    // Strong hidden or unsecured Wi-Fi AP in close proximity (>= -66 dBm)
    if ((ap.ssid.isEmpty || sec == WifiSecurityKind.open) && ap.level >= -66) return true;
    return false;
  }

  Future<(bool, String?, List<LanDeviceInfo>, List<LanDeviceInfo>, List<LanDeviceInfo>)> _runNativeLanScan(
      Map<String, String> trustedMap) async {
    try {
      final raw = await _native.invokeMapMethod<String, dynamic>('scanLanDevices');
      if (raw == null) {
        return (false, null, <LanDeviceInfo>[], <LanDeviceInfo>[], <LanDeviceInfo>[]);
      }
      final connected = raw['connected'] == true;
      final subnet = raw['subnet'] as String?;
      final list = (raw['devices'] as List?) ?? const [];

      final cams = <LanDeviceInfo>[];
      final others = <LanDeviceInfo>[];
      final trusted = <LanDeviceInfo>[];

      for (final item in list) {
        if (item is! Map) continue;
        final ip = (item['ip'] ?? '').toString();
        final mac = (item['mac'] as String?)?.toLowerCase();
        final hostname = item['hostname'] as String?;
        final ports = ((item['ports'] as List?) ?? const []).whereType<num>().map((e) => e.toInt()).toList();
        final banners = ((item['banners'] as List?) ?? const []).map((e) => e.toString()).toList();
        final tags = ((item['tags'] as List?) ?? const []).map((e) => e.toString()).toList();

        final trustKey = (mac != null && mac.isNotEmpty) ? mac : ip;
        final isTrusted = trustedMap.containsKey(trustKey) || trustedMap.containsKey(ip);

        final oui = (mac != null && mac.length >= 8) ? mac.substring(0, 8) : '';
        final vendor = _cameraMacOui[oui];

        final hasCamPort = ports.any(_dedicatedCameraPorts.contains);
        final hasCamTag = tags.any((t) =>
            t == 'ONVIF' || t == 'Hikvision SADP' || t == 'Dahua' || t == 'XMeye/ICSee' || t == 'Tuya IoT');
        final joinedText = '${banners.join(' ')} ${hostname ?? ''} ${tags.join(' ')}'.toLowerCase();
        final hasCamBanner = _cameraBannerKeywords.any((k) => joinedText.contains(k));

        final isCam = !isTrusted && (hasCamPort || hasCamTag || hasCamBanner || vendor != null);
        final reasons = <String>[];
        if (isTrusted) reasons.add('Trusted: ${trustedMap[trustKey] ?? trustedMap[ip] ?? 'Saved'}');
        if (hasCamTag) reasons.add(tags.join(', '));
        if (hasCamPort) {
          final hitPorts = ports.where(_dedicatedCameraPorts.contains).join(', ');
          reasons.add('Camera port(s): $hitPorts');
        }
        if (vendor != null) reasons.add('Vendor: $vendor');
        if (hasCamBanner && reasons.isEmpty) reasons.add('Camera HTTP/RTSP signature');

        final info = LanDeviceInfo(
          ip: ip,
          mac: mac,
          vendor: vendor,
          hostname: hostname,
          ports: ports,
          banners: banners,
          tags: tags,
          isSuspectedCamera: isCam,
          reason: reasons.isNotEmpty ? reasons.join(' • ') : 'Active Wi-Fi LAN host',
        );
        if (isTrusted) {
          trusted.add(info);
        } else if (isCam) {
          cams.add(info);
        } else {
          others.add(info);
        }
      }

      return (connected, subnet, cams, others, trusted);
    } catch (_) {
      return (false, null, <LanDeviceInfo>[], <LanDeviceInfo>[], <LanDeviceInfo>[]);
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

  // ---------------------------------------------------------------- Mode 2: Proximity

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
      final match = list
          .where((e) => e.bssid == _trackedAp!.bssid || (e.ssid.isNotEmpty && e.ssid == _trackedAp!.ssid))
          .firstOrNull;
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
                subtitle: 'Wi-Fi CCTV, LAN protocols & EMF detector',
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
    final totalHits = _cameraLanDevices.length + _suspiciousWifi.length;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 100),
      child: Column(
        children: [
          _buildRadarButton(),
          const SizedBox(height: 20),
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
                        'Location denied — Wi-Fi AP scan skipped (LAN CCTV scan still runs if connected to Wi-Fi).',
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
              width: 215,
              height: 215,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: CyberColors.red.withValues(alpha: 0.38), width: 2),
              ),
            )
                .animate(onPlay: (c) => c.repeat())
                .scale(begin: const Offset(0.55, 0.55), end: const Offset(1.15, 1.15), duration: 1600.ms)
                .fadeOut(duration: 1600.ms),
          Container(
            width: 132,
            height: 132,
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
                size: 42,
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
          child: const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Multi-Protocol CCTV & Wi-Fi Cam Discovery', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 13)),
              SizedBox(height: 8),
              Text(
                '• Scans room Wi-Fi LAN directly (even when VPN is ON)\n'
                '• Detects V380 (8899/5050), ICSee/XMeye (34567/34569), Hikvision (8000/SADP), Dahua (37777/37810), Tapo (2020), Tuya (6666/6668), ONVIF & RTSP (554)\n'
                '• Lists all active Wi-Fi LAN devices + nearby Wi-Fi APs\n'
                '• Hardware EMF Magnetometer for non-Wi-Fi hidden lenses',
                style: TextStyle(color: CyberColors.textSecondary, fontSize: 12, height: 1.5),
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
        const Text('DEEP SCANNING ROOM WI-FI & LAN…',
            style: TextStyle(color: CyberColors.red, fontSize: 13, fontWeight: FontWeight.w800, letterSpacing: 1.4)),
        const SizedBox(height: 8),
        Text(_scanStage, style: const TextStyle(color: CyberColors.textSecondary, fontSize: 12), textAlign: TextAlign.center),
      ],
    );
  }

  Widget _buildResults(int totalHits) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!_wifiConnected)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: CyberCard(
              borderColor: CyberColors.amber.withValues(alpha: 0.35),
              backgroundColor: CyberColors.amber.withValues(alpha: 0.08),
              child: const Row(
                children: [
                  Icon(CupertinoIcons.wifi_slash, color: CyberColors.amber, size: 19),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Not connected to Wi-Fi — connect your phone to the room Wi-Fi router so we can scan CCTV cameras paired to that router.',
                      style: TextStyle(color: Colors.white70, fontSize: 11, height: 1.4),
                    ),
                  ),
                ],
              ),
            ),
          ),

        // Top summary banner
        CyberCard(
          borderColor: (totalHits > 0 ? CyberColors.red : CyberColors.green).withValues(alpha: 0.4),
          backgroundColor: (totalHits > 0 ? CyberColors.red : CyberColors.green).withValues(alpha: 0.09),
          child: Row(
            children: [
              Icon(
                totalHits > 0 ? CupertinoIcons.exclamationmark_triangle_fill : CupertinoIcons.checkmark_shield_fill,
                color: totalHits > 0 ? CyberColors.red : CyberColors.green,
                size: 28,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      totalHits > 0
                          ? '$totalHits SUSPECTED CAMERA${totalHits == 1 ? '' : 'S'} FOUND'
                          : 'NO OBVIOUS CAMERA PORTS FOUND',
                      style: TextStyle(
                        color: totalHits > 0 ? CyberColors.red : CyberColors.green,
                        fontWeight: FontWeight.w800,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _wifiConnected
                          ? 'Scanned ${_scannedSubnet ?? 'Wi-Fi LAN'} • ${_cameraLanDevices.length + _otherLanDevices.length} LAN host(s) • ${_allWifi.length} Wi-Fi AP(s)'
                          : 'Wi-Fi AP scan only (${_allWifi.length} nearby APs)',
                      style: const TextStyle(color: Colors.white70, fontSize: 11),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),

        // 1. Suspected LAN Cameras
        if (_cameraLanDevices.isNotEmpty) ...[
          const SizedBox(height: 18),
          CyberSectionHeader(title: 'Suspected CCTV / IP Cameras (${_cameraLanDevices.length})'),
          const SizedBox(height: 8),
          ..._cameraLanDevices.map((d) => _buildLanDeviceCard(d, isCamera: true)),
        ],

        // 2. Suspicious Wi-Fi APs
        if (_suspiciousWifi.isNotEmpty) ...[
          const SizedBox(height: 18),
          CyberSectionHeader(title: 'Suspicious Wi-Fi Broadcasts (${_suspiciousWifi.length})'),
          const SizedBox(height: 8),
          ..._suspiciousWifi.map((ap) => _buildWifiApCard(ap, highlight: true)),
        ],

        // 3. All Other Active LAN Hosts
        if (_otherLanDevices.isNotEmpty) ...[
          const SizedBox(height: 18),
          CyberSectionHeader(title: 'Unknown Wi-Fi LAN Devices (${_otherLanDevices.length})'),
          const SizedBox(height: 8),
          ..._otherLanDevices.map((d) => _buildLanDeviceCard(d, isCamera: false)),
        ],

        // 4. Whitelisted Trusted Room Devices
        if (_trustedLanDevices.isNotEmpty) ...[
          const SizedBox(height: 18),
          CyberSectionHeader(title: 'Trusted Room Devices (${_trustedLanDevices.length})'),
          const SizedBox(height: 8),
          ..._trustedLanDevices.map((d) => _buildLanDeviceCard(d, isCamera: false, isTrusted: true)),
        ],

        // 4. All Nearby Wi-Fi APs (with Track option)
        if (_allWifi.isNotEmpty) ...[
          const SizedBox(height: 18),
          CyberSectionHeader(title: 'Nearby Wi-Fi Signals (${_allWifi.length})'),
          const SizedBox(height: 8),
          ..._allWifi.take(12).map((ap) => _buildWifiApCard(ap, highlight: false)),
        ],

        const SizedBox(height: 16),
        Center(
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              TextButton.icon(
                onPressed: _startScan,
                icon: const Icon(CupertinoIcons.refresh, color: CyberColors.cyan),
                label: const Text('Scan Again', style: TextStyle(color: CyberColors.cyan, fontWeight: FontWeight.bold)),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () => _switchMode(1),
                icon: const Icon(CupertinoIcons.waveform_path_ecg, size: 15),
                label: const Text('EMF Sweep'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white70,
                  side: const BorderSide(color: Colors.white24),
                ),
              ),
            ],
          ),
        ),
      ],
    ).animate().fadeIn();
  }

  Future<void> _toggleTrust(LanDeviceInfo d, bool currentlyTrusted) async {
    final key = (d.mac != null && d.mac!.isNotEmpty) ? d.mac! : d.ip;
    if (currentlyTrusted) {
      await WarpStorage.removeTrustedLanDevice(key);
      await WarpStorage.removeTrustedLanDevice(d.ip);
      _trustedMap.remove(key);
      _trustedMap.remove(d.ip);
    } else {
      final label = d.hostname?.isNotEmpty == true ? d.hostname! : (d.vendor ?? 'Room Device');
      await WarpStorage.setTrustedLanDevice(key, label);
      _trustedMap[key] = label;
    }
    if (!mounted) return;
    setState(() {
      final all = [..._cameraLanDevices, ..._otherLanDevices, ..._trustedLanDevices];
      _cameraLanDevices = [];
      _otherLanDevices = [];
      _trustedLanDevices = [];
      for (final item in all) {
        final k = (item.mac != null && item.mac!.isNotEmpty) ? item.mac! : item.ip;
        final trusted = _trustedMap.containsKey(k) || _trustedMap.containsKey(item.ip);
        if (trusted) {
          _trustedLanDevices.add(item);
        } else if (item.isSuspectedCamera) {
          _cameraLanDevices.add(item);
        } else {
          _otherLanDevices.add(item);
        }
      }
    });
  }

  Widget _buildLanDeviceCard(LanDeviceInfo d, {required bool isCamera, bool isTrusted = false}) {
    final col = isTrusted ? CyberColors.green : (isCamera ? CyberColors.red : CyberColors.cyan);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: CyberCard(
        padding: const EdgeInsets.all(14),
        radius: 16,
        borderColor: isCamera ? CyberColors.red.withValues(alpha: 0.45) : (isTrusted ? CyberColors.green.withValues(alpha: 0.3) : null),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(color: col.withValues(alpha: 0.14), shape: BoxShape.circle),
                  child: Icon(
                    isTrusted ? CupertinoIcons.checkmark_seal_fill : (isCamera ? CupertinoIcons.videocam_fill : CupertinoIcons.device_laptop),
                    color: col,
                    size: 18,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        d.hostname != null && d.hostname!.isNotEmpty ? '${d.ip} (${d.hostname})' : d.ip,
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 13),
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        d.mac != null ? 'MAC ${d.mac}${d.vendor != null ? ' • ${d.vendor}' : ''}' : d.reason,
                        style: const TextStyle(color: CyberColors.textSecondary, fontSize: 11),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                GestureDetector(
                  onTap: () => _toggleTrust(d, isTrusted),
                  child: CyberBadge(
                    label: isTrusted ? 'TRUSTED' : (isCamera ? 'CAMERA • TRUST?' : 'TRUST'),
                    color: col,
                  ),
                ),
              ],
            ),
            if (d.ports.isNotEmpty || d.banners.isNotEmpty || isCamera) ...[
              const SizedBox(height: 8),
              if (isCamera)
                Text(d.reason, style: const TextStyle(color: CyberColors.red, fontSize: 11, fontWeight: FontWeight.w600)),
              if (d.ports.isNotEmpty)
                Text('Open ports: ${d.ports.join(', ')}',
                    style: const TextStyle(color: CyberColors.textSecondary, fontSize: 11)),
              if (d.banners.isNotEmpty)
                Text(d.banners.take(2).join(' | '),
                    style: const TextStyle(color: Colors.white70, fontSize: 10), maxLines: 2, overflow: TextOverflow.ellipsis),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildWifiApCard(WiFiAccessPoint ap, {required bool highlight}) {
    final oui = ap.bssid.length >= 8 ? ap.bssid.substring(0, 8).toLowerCase() : '';
    final vendor = _cameraMacOui[oui];
    final col = highlight ? CyberColors.red : CyberColors.cyan;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: CyberCard(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        radius: 15,
        borderColor: highlight ? CyberColors.red.withValues(alpha: 0.4) : null,
        onTap: () => _startProximityFor(ap),
        child: Row(
          children: [
            Icon(highlight ? CupertinoIcons.camera_fill : CupertinoIcons.wifi, color: col, size: 18),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(ap.ssid.isNotEmpty ? ap.ssid : 'Hidden SSID',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13),
                      overflow: TextOverflow.ellipsis),
                  Text('MAC ${ap.bssid}${vendor != null ? ' • $vendor' : ''} • ${ap.level} dBm',
                      style: const TextStyle(color: CyberColors.textSecondary, fontSize: 10),
                      overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
            const CyberBadge(label: 'TRACK', color: CyberColors.cyan),
          ],
        ),
      ),
    );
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
          SizedBox(
            width: double.infinity,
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
                    'Pick any Wi-Fi AP below to track its live RSSI dBm as you walk closer to the hidden transmitter.',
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
              ..._allWifi.take(12).map((ap) => Padding(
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
