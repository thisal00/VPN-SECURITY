import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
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
  const LanCameraHit({required this.ip, required this.port, required this.service});
}

class SpyCameraDetector extends StatefulWidget {
  const SpyCameraDetector({super.key});

  @override
  State<SpyCameraDetector> createState() => _SpyCameraDetectorState();
}

class _SpyCameraDetectorState extends State<SpyCameraDetector> {
  bool _isScanning = false;
  bool _hasScanned = false;
  bool _locationDenied = false;
  String _scanStage = '';
  int _scannedHosts = 0;

  List<WiFiAccessPoint> _suspiciousWifi = [];
  List<LanCameraHit> _lanHits = [];

  static const _cameraSsidSignatures = [
    'cam', 'ipcam', 'hd-', 'ptz', 'v380', 'blink', 'nest', 'ring',
    'xiaomi', 'hikvision', 'dahua', 'ezviz', 'wyze', 'spy', '720p', '1080p', 'tapo', 'reolink',
  ];

  // Well-known IP camera & IoT module OUI prefixes (lowercase)
  static const _cameraMacOui = {
    'c0:56:e3': 'Hikvision',
    '44:19:b6': 'Hikvision',
    'bc:ad:28': 'Hikvision',
    '3c:ef:8c': 'Dahua',
    'e0:50:8b': 'Dahua',
    'ac:cc:8e': 'Axis Camera',
    '00:40:8c': 'Axis Camera',
    '2c:aa:8e': 'Wyze Labs',
    '7c:78:b2': 'Wyze / IoT',
    'ec:71:db': 'Reolink',
    'b4:a3:82': 'Hikvision',
  };

  static const _cameraPorts = <int, String>{
    554: 'RTSP Video Stream',
    8000: 'Hikvision / IP Cam Control',
    37777: 'Dahua DVR / Camera',
    8080: 'Alt HTTP / Webcam Stream',
  };

  Future<void> _startScan() async {
    setState(() {
      _isScanning = true;
      _hasScanned = false;
      _locationDenied = false;
      _suspiciousWifi = [];
      _lanHits = [];
      _scannedHosts = 0;
      _scanStage = 'Checking permissions & nearby Wi-Fi…';
    });

    var loc = await Permission.locationWhenInUse.status;
    if (!loc.isGranted) loc = await Permission.locationWhenInUse.request();
    final denied = !loc.isGranted;

    List<WiFiAccessPoint> wifiHits = [];
    if (!denied) {
      final surrounding = await WifiSecurityService.scanSurroundingNetworks();
      wifiHits = surrounding.where((ap) {
        final ssidLower = ap.ssid.toLowerCase();
        final oui = ap.bssid.length >= 8 ? ap.bssid.substring(0, 8).toLowerCase() : '';
        return _cameraSsidSignatures.any((sig) => ssidLower.contains(sig)) ||
            _cameraMacOui.containsKey(oui);
      }).toList();
    }

    if (!mounted) return;
    setState(() {
      _locationDenied = denied;
      _suspiciousWifi = wifiHits;
      _scanStage = 'Probing local Wi-Fi subnet for RTSP/IP camera ports…';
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

  Future<List<LanCameraHit>> _scanLocalSubnetForCameras() async {
    final hits = <LanCameraHit>[];
    String? ip;
    try {
      ip = await NetworkInfo().getWifiIP();
    } catch (_) {}
    if (ip == null || ip.isEmpty) return hits;

    final parts = ip.split('.');
    if (parts.length != 4) return hits;
    // Only probe private RFC1918 LANs (192.168.x.x or 10.x.x.x)
    final isPrivateLan = parts[0] == '192' && parts[1] == '168' || parts[0] == '10';
    if (!isPrivateLan) return hits;

    final prefix = '${parts[0]}.${parts[1]}.${parts[2]}';
    final myHost = int.tryParse(parts[3]) ?? -1;

    // Scan hosts 1..254 in parallel batches of 32 with fast 260ms timeout
    const batchSize = 32;
    for (int start = 1; start <= 254; start += batchSize) {
      if (!mounted) break;
      final end = (start + batchSize - 1).clamp(1, 254);
      final futures = <Future<void>>[];
      for (int h = start; h <= end; h++) {
        if (h == myHost) continue;
        final target = '$prefix.$h';
        futures.add(_probeHost(target, hits));
      }
      await Future.wait(futures);
      if (mounted) setState(() => _scannedHosts = end);
    }
    return hits;
  }

  Future<void> _probeHost(String ip, List<LanCameraHit> hits) async {
    for (final entry in _cameraPorts.entries) {
      try {
        final socket = await Socket.connect(ip, entry.key, timeout: const Duration(milliseconds: 260));
        socket.destroy();
        hits.add(LanCameraHit(ip: ip, port: entry.key, service: entry.value));
        return; // One open camera port per IP is enough
      } catch (_) {}
    }
  }

  @override
  Widget build(BuildContext context) {
    final totalHits = _suspiciousWifi.length + _lanHits.length;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 100),
          child: Column(
            children: [
              const CyberScreenHeader(
                title: 'Spy Cam Detector',
                subtitle: 'Wi-Fi SSID/OUI + LAN RTSP camera scanner',
                icon: CupertinoIcons.video_camera,
                accent: CyberColors.red,
              ),
              const SizedBox(height: 30),
              _buildRadarScanner(),
              const SizedBox(height: 28),
              if (_locationDenied)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: CyberCard(
                    borderColor: CyberColors.amber.withValues(alpha: 0.35),
                    backgroundColor: CyberColors.amber.withValues(alpha: 0.08),
                    child: Row(
                      children: [
                        const Icon(CupertinoIcons.location_slash_fill, color: CyberColors.amber, size: 20),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Text(
                            'Location permission denied — Wi-Fi SSID scan skipped (LAN port scan still works).',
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
        ),
      ),
    );
  }

  Widget _buildRadarScanner() {
    return GestureDetector(
      onTap: _isScanning ? null : _startScan,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (_isScanning)
            Container(
              width: 240,
              height: 240,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: CyberColors.red.withValues(alpha: 0.35), width: 2),
              ),
            )
                .animate(onPlay: (c) => c.repeat())
                .scale(begin: const Offset(0.55, 0.55), end: const Offset(1.15, 1.15), duration: 1800.ms)
                .fadeOut(duration: 1800.ms),
          Container(
            width: 140,
            height: 140,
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
                size: 46,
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
        const Text(
          'TAP RADAR TO SCAN',
          style: TextStyle(color: CyberColors.textSecondary, fontSize: 13, fontWeight: FontWeight.w800, letterSpacing: 1.8),
        ),
        const SizedBox(height: 14),
        CyberCard(
          child: const Text(
            'Checks two layers:\n'
            '1) Nearby Wi-Fi APs matching known camera SSIDs & hardware MAC prefixes (Hikvision, Dahua, Wyze, Reolink, etc.).\n'
            '2) Devices on your local Wi-Fi subnet exposing RTSP (554) or IP camera control ports.',
            style: TextStyle(color: CyberColors.textSecondary, fontSize: 12, height: 1.5),
          ),
        ),
      ],
    ).animate().fadeIn();
  }

  Widget _buildScanningInfo() {
    return Column(
      children: [
        const Text(
          'SCANNING SPECTRUM & LAN…',
          style: TextStyle(color: CyberColors.red, fontSize: 13, fontWeight: FontWeight.w800, letterSpacing: 1.6),
        ),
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
            child: const Column(
              children: [
                Icon(CupertinoIcons.checkmark_shield_fill, color: CyberColors.green, size: 42),
                SizedBox(height: 10),
                Text('NO COVERT CAMERAS FOUND', style: TextStyle(color: CyberColors.green, fontWeight: FontWeight.w800, fontSize: 14)),
                SizedBox(height: 6),
                Text(
                  'No matching Wi-Fi camera broadcasts or open RTSP/IP-camera ports were found on the current network.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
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
              const Icon(CupertinoIcons.exclamationmark_triangle_fill, color: CyberColors.red, size: 28),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '$totalHits suspicious camera/streaming signal${totalHits == 1 ? '' : 's'} detected',
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 14),
                ),
              ),
            ],
          ),
        ),
        if (_lanHits.isNotEmpty) ...[
          const SizedBox(height: 18),
          const CyberSectionHeader(title: 'Local Network Camera Ports'),
          const SizedBox(height: 8),
          ..._lanHits.map((hit) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: CyberCard(
                  padding: const EdgeInsets.all(14),
                  radius: 16,
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(color: CyberColors.red.withValues(alpha: 0.15), shape: BoxShape.circle),
                        child: const Icon(CupertinoIcons.videocam_fill, color: CyberColors.red, size: 20),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(hit.ip, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 14)),
                            Text('${hit.service} (Port ${hit.port})', style: const TextStyle(color: CyberColors.textSecondary, fontSize: 11)),
                          ],
                        ),
                      ),
                      const CyberBadge(label: 'LAN DEVICE', color: CyberColors.red),
                    ],
                  ),
                ),
              )),
        ],
        if (_suspiciousWifi.isNotEmpty) ...[
          const SizedBox(height: 18),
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
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(color: CyberColors.red.withValues(alpha: 0.15), shape: BoxShape.circle),
                      child: const Icon(CupertinoIcons.camera_fill, color: CyberColors.red, size: 20),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(ap.ssid.isNotEmpty ? ap.ssid : 'Hidden SSID',
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 14)),
                          Text(
                            'MAC ${ap.bssid}${vendor != null ? ' • $vendor' : ''}',
                            style: const TextStyle(color: CyberColors.textSecondary, fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                    Text('${ap.level} dBm', style: const TextStyle(color: CyberColors.red, fontWeight: FontWeight.bold, fontSize: 12)),
                  ],
                ),
              ),
            );
          }),
        ],
        const SizedBox(height: 16),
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
}
