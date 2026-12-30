import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart' as lat_lng;
import 'package:permission_handler/permission_handler.dart';

import 'security_utils.dart';
import 'ui/cyber_theme.dart';

enum TowerLocationSource { database, unmapped }

class RealCellTower {
  final String radioType; // LTE, NR, WCDMA, GSM
  final bool isRegistered;
  final int? cid;
  final int? tac;
  final int? pci;
  final int? arfcn;
  final String? mcc;
  final String? mnc;
  final List<int> bands;
  final int? bandwidthKhz;
  final int? dbm;
  final int? rsrp;
  final int? rsrq;
  final int? sinr;
  final int? timingAdvance;
  final int? asu;
  final int level;
  double? latitude;
  double? longitude;
  double? rangeMeters;
  String? locationProvider;
  TowerLocationSource locationSource;

  RealCellTower({
    required this.radioType,
    required this.isRegistered,
    this.cid,
    this.tac,
    this.pci,
    this.arfcn,
    this.mcc,
    this.mnc,
    this.bands = const [],
    this.bandwidthKhz,
    this.dbm,
    this.rsrp,
    this.rsrq,
    this.sinr,
    this.timingAdvance,
    this.asu,
    this.level = 0,
    this.latitude,
    this.longitude,
    this.rangeMeters,
    this.locationProvider,
    this.locationSource = TowerLocationSource.unmapped,
  });

  String get cacheKey => '$radioType:${mcc ?? ''}:${mnc ?? ''}:${tac ?? ''}:${cid ?? ''}';

  bool get hasCoordinates => latitude != null && longitude != null;

  bool get canLookup =>
      cid != null && cid! > 0 && tac != null && tac! > 0 && (mcc ?? '').isNotEmpty && (mnc ?? '').isNotEmpty;

  String get displayName {
    final tech = switch (radioType) {
      'NR' => '5G NR gNodeB',
      'LTE' => '4G LTE eNodeB',
      'WCDMA' => '3G NodeB',
      'GSM' => '2G BTS',
      _ => 'Cell Tower',
    };
    return cid != null ? '$tech #$cid' : (pci != null ? '$tech PCI $pci' : tech);
  }

  String get bandLabel {
    if (bands.isNotEmpty) {
      final b = bands.map((e) => radioType == 'NR' ? 'n$e' : 'B$e').join(', ');
      return arfcn != null ? '$b (ARFCN $arfcn)' : b;
    }
    if (arfcn != null) return 'ARFCN $arfcn';
    return radioType;
  }

  /// LTE Timing Advance is ~78.12m per step (3GPP) or ~554m depending on Android unit;
  /// Android CellSignalStrengthLte.getTimingAdvance() returns TA index (1 TA ≈ 78m).
  double? get timingAdvanceMeters =>
      timingAdvance != null && timingAdvance! >= 0 ? (timingAdvance! * 78.12).clamp(78.0, 50000.0) : null;
}

class _CachedTowerGeo {
  final double? lat;
  final double? lon;
  final double? range;
  final String? provider;
  const _CachedTowerGeo({this.lat, this.lon, this.range, this.provider});
}

class CellularTrackerScreen extends StatefulWidget {
  const CellularTrackerScreen({super.key});

  @override
  State<CellularTrackerScreen> createState() => _CellularTrackerScreenState();
}

class _CellularTrackerScreenState extends State<CellularTrackerScreen> {
  static const _native = MethodChannel('com.warpshield.vpn/native');
  static final Map<String, _CachedTowerGeo> _geoCache = {};

  int _selectedTab = 0; // 0: Map, 1: Telemetry, 2: Azimuth, 3: Towers

  bool _isLoading = true;
  bool _isLocating = false;
  bool _locationPermissionDenied = false;
  bool _phonePermissionDenied = false;
  bool _gpsServiceDisabled = false;

  // Alarm
  bool _alarmEnabled = true;
  int _alarmThresholdDbm = -108;
  DateTime? _lastAlertAt;

  // Ping
  bool _isPinging = false;
  int? _lastPingMs;
  String _pingStatus = 'Tap Ping Test to measure cellular/edge round-trip latency';

  // Map & GPS
  lat_lng.LatLng? _userLocation;
  double? _gpsAccuracy;
  final MapController _mapController = MapController();
  int _mapTileStyle = 0; // 0: Dark, 1: OSM, 2: Clean Light

  // Real Modem Telemetry
  String _operatorName = 'Detecting Carrier…';
  String _simOperatorName = '';
  String _networkType = 'Unknown';
  String _countryIso = '';
  String _connectionMedium = 'Checking…';
  String? _mccMnc;
  int? _primaryDbm;
  int? _primaryLevel;

  List<RealCellTower> _cells = [];
  RealCellTower? _selectedTower;

  final List<FlSpot> _signalHistory = [];
  int _sampleIdx = 0;
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    _initAll();
    _pollTimer = Timer.periodic(const Duration(seconds: 3), (_) => _refreshCellTelemetry());
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _initAll() async {
    if (mounted) setState(() => _isLoading = true);
    await _requestPermissions();
    await Future.wait([
      _determineUserPosition(),
      _detectConnectivity(),
    ]);
    await _refreshCellTelemetry(resolveGeo: true);
    if (mounted) setState(() => _isLoading = false);
  }

  Future<void> _requestPermissions() async {
    var loc = await Permission.locationWhenInUse.status;
    if (!loc.isGranted) {
      loc = await Permission.locationWhenInUse.request();
    }
    var phone = await Permission.phone.status;
    if (!phone.isGranted) {
      phone = await Permission.phone.request();
    }
    if (mounted) {
      setState(() {
        _locationPermissionDenied = !loc.isGranted;
        _phonePermissionDenied = !phone.isGranted;
      });
    }
  }

  Future<void> _detectConnectivity() async {
    try {
      final res = await Connectivity().checkConnectivity();
      if (!mounted) return;
      setState(() {
        if (res.contains(ConnectivityResult.vpn)) {
          _connectionMedium = 'WARP Encrypted Tunnel';
        } else if (res.contains(ConnectivityResult.mobile)) {
          _connectionMedium = 'Cellular Mobile Data';
        } else if (res.contains(ConnectivityResult.wifi)) {
          _connectionMedium = 'Wi-Fi (Cellular Standby)';
        } else {
          _connectionMedium = 'Offline';
        }
      });
    } catch (_) {}
  }

  Future<void> _determineUserPosition() async {
    if (mounted) setState(() => _isLocating = true);
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) {
        if (mounted) setState(() => _gpsServiceDisabled = true);
        return;
      }
      if (mounted) setState(() => _gpsServiceDisabled = false);

      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
        if (mounted) setState(() => _locationPermissionDenied = true);
        return;
      }

      // Fast last-known first, then accurate fix
      final last = await Geolocator.getLastKnownPosition();
      if (last != null && mounted && _userLocation == null) {
        setState(() {
          _userLocation = lat_lng.LatLng(last.latitude, last.longitude);
          _gpsAccuracy = last.accuracy;
        });
      }

      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 6),
        ),
      );
      if (!mounted) return;
      setState(() {
        _userLocation = lat_lng.LatLng(pos.latitude, pos.longitude);
        _gpsAccuracy = pos.accuracy;
        _locationPermissionDenied = false;
      });
      try {
        _mapController.move(_userLocation!, _mapController.camera.zoom);
      } catch (_) {}
    } catch (_) {
      // keep last known if any
    } finally {
      if (mounted) setState(() => _isLocating = false);
    }
  }

  Future<void> _refreshCellTelemetry({bool resolveGeo = false}) async {
    try {
      final raw = await _native.invokeMapMethod<String, dynamic>('getCellInfo');
      if (raw == null || !mounted) return;

      final opName = (raw['operatorName'] as String?)?.trim() ?? '';
      final simOp = (raw['simOperatorName'] as String?)?.trim() ?? '';
      final netOp = (raw['networkOperator'] as String?)?.trim() ?? '';
      final country = (raw['countryIso'] as String?)?.trim().toUpperCase() ?? '';
      final netType = (raw['networkType'] as String?)?.trim();
      final fallbackDbm = (raw['signalDbm'] as num?)?.toInt();
      final fallbackLevel = (raw['signalLevel'] as num?)?.toInt();

      final rawCells = (raw['cells'] as List?) ?? const [];
      final parsed = <RealCellTower>[];
      for (final item in rawCells) {
        if (item is! Map) continue;
        final bandsRaw = (item['bands'] as List?) ?? const [];
        final tower = RealCellTower(
          radioType: (item['type'] ?? 'LTE').toString(),
          isRegistered: item['registered'] == true,
          cid: (item['cid'] as num?)?.toInt(),
          tac: (item['tac'] as num?)?.toInt(),
          pci: (item['pci'] as num?)?.toInt(),
          arfcn: (item['arfcn'] as num?)?.toInt(),
          mcc: item['mcc']?.toString(),
          mnc: item['mnc']?.toString(),
          bands: bandsRaw.whereType<num>().map((e) => e.toInt()).toList(),
          bandwidthKhz: (item['bandwidth'] as num?)?.toInt(),
          dbm: (item['dbm'] as num?)?.toInt(),
          rsrp: (item['rsrp'] as num?)?.toInt(),
          rsrq: (item['rsrq'] as num?)?.toInt(),
          sinr: (item['sinr'] as num?)?.toInt(),
          timingAdvance: (item['ta'] as num?)?.toInt(),
          asu: (item['asu'] as num?)?.toInt(),
          level: (item['level'] as num?)?.toInt() ?? 0,
        );
        // Apply cached geo if already looked up
        final cached = _geoCache[tower.cacheKey];
        if (cached != null && cached.lat != null && cached.lon != null) {
          tower.latitude = cached.lat;
          tower.longitude = cached.lon;
          tower.rangeMeters = cached.range;
          tower.locationProvider = cached.provider;
          tower.locationSource = TowerLocationSource.database;
        }
        parsed.add(tower);
      }

      // Serving cell(s) first, then strongest signal
      parsed.sort((a, b) {
        if (a.isRegistered != b.isRegistered) return a.isRegistered ? -1 : 1;
        return (b.dbm ?? -150).compareTo(a.dbm ?? -150);
      });

      final serving = parsed.where((c) => c.isRegistered).firstOrNull ?? parsed.firstOrNull;
      final measuredDbm = serving?.dbm ?? fallbackDbm;

      setState(() {
        _operatorName = opName.isNotEmpty
            ? opName
            : (simOp.isNotEmpty ? simOp : 'No Cellular Carrier');
        _simOperatorName = simOp;
        _mccMnc = netOp.isNotEmpty ? netOp : null;
        _countryIso = country;
        if (netType != null && netType.isNotEmpty) _networkType = netType;
        _cells = parsed;
        if (_selectedTower == null || !parsed.any((c) => c.cacheKey == _selectedTower!.cacheKey)) {
          _selectedTower = serving;
        } else {
          _selectedTower = parsed.firstWhere(
            (c) => c.cacheKey == _selectedTower!.cacheKey,
            orElse: () => serving ?? _selectedTower!,
          );
        }
        _primaryDbm = measuredDbm;
        _primaryLevel = serving?.level ?? fallbackLevel;

        if (measuredDbm != null && measuredDbm < 0 && measuredDbm > -150) {
          _signalHistory.add(FlSpot(_sampleIdx.toDouble(), measuredDbm.toDouble()));
          _sampleIdx++;
          if (_signalHistory.length > 30) _signalHistory.removeAt(0);
        }
      });

      if (_alarmEnabled && measuredDbm != null && measuredDbm <= _alarmThresholdDbm) {
        _triggerWeakSignalAlert(measuredDbm);
      }

      if (resolveGeo || parsed.any((c) => c.canLookup && !_geoCache.containsKey(c.cacheKey))) {
        await _resolveTowerCoordinates(parsed);
      }
    } catch (e) {
      debugPrint('Cell telemetry error: $e');
    }
  }

  /// Resolves real physical cell tower lat/lon via BeaconDB (open MLS successor)
  /// and Mylnikov OpenCellID proxy. Results are cached per Cell ID.
  Future<void> _resolveTowerCoordinates(List<RealCellTower> towers) async {
    final pending = towers.where((t) => t.canLookup && !_geoCache.containsKey(t.cacheKey)).take(6).toList();
    if (pending.isEmpty) return;

    await Future.wait(pending.map((tower) async {
      final geo = await _lookupCellGeo(tower);
      _geoCache[tower.cacheKey] = geo;
      if (geo.lat != null && geo.lon != null) {
        tower.latitude = geo.lat;
        tower.longitude = geo.lon;
        tower.rangeMeters = geo.range;
        tower.locationProvider = geo.provider;
        tower.locationSource = TowerLocationSource.database;
      }
    }));

    if (mounted) setState(() {});
  }

  Future<_CachedTowerGeo> _lookupCellGeo(RealCellTower tower) async {
    final mcc = int.tryParse(tower.mcc ?? '');
    final mnc = int.tryParse(tower.mnc ?? '');
    if (mcc == null || mnc == null || tower.tac == null || tower.cid == null) {
      return const _CachedTowerGeo();
    }

    // 1. BeaconDB (Ichnaea v1 API, open crowd-sourced cell database, no key)
    try {
      final ichnaeaRadio = switch (tower.radioType) {
        'NR' => 'nr',
        'WCDMA' => 'wcdma',
        'GSM' => 'gsm',
        _ => 'lte',
      };
      final res = await http
          .post(
            Uri.parse('https://api.beacondb.net/v1/geolocate'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({
              'considerIp': false,
              'cellTowers': [
                {
                  'radioType': ichnaeaRadio,
                  'mobileCountryCode': mcc,
                  'mobileNetworkCode': mnc,
                  'locationAreaCode': tower.tac,
                  'cellId': tower.cid,
                }
              ],
            }),
          )
          .timeout(const Duration(seconds: 5));

      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        final loc = data['location'] as Map<String, dynamic>?;
        final lat = (loc?['lat'] as num?)?.toDouble();
        final lon = (loc?['lng'] as num?)?.toDouble();
        final acc = (data['accuracy'] as num?)?.toDouble();
        if (lat != null && lon != null) {
          return _CachedTowerGeo(lat: lat, lon: lon, range: acc ?? 450, provider: 'BeaconDB');
        }
      }
    } catch (_) {}

    // 2. Mylnikov OpenCellID + Mozilla open lookup
    try {
      final uri = Uri.parse(
        'https://api.mylnikov.org/geolocation/cell?v=1.1&data=open&mcc=$mcc&mnc=$mnc&lac=${tower.tac}&cellid=${tower.cid}',
      );
      final res = await http.get(uri).timeout(const Duration(seconds: 5));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        if (data['result'] == 200 && data['data'] is Map) {
          final d = data['data'] as Map<String, dynamic>;
          final lat = (d['lat'] as num?)?.toDouble();
          final lon = (d['lon'] as num?)?.toDouble();
          final range = (d['range'] as num?)?.toDouble();
          if (lat != null && lon != null) {
            return _CachedTowerGeo(lat: lat, lon: lon, range: range ?? 500, provider: 'OpenCellDB');
          }
        }
      }
    } catch (_) {}

    return const _CachedTowerGeo();
  }

  void _triggerWeakSignalAlert(int dbm) {
    final now = DateTime.now();
    if (_lastAlertAt != null && now.difference(_lastAlertAt!).inSeconds < 30) return;
    _lastAlertAt = now;
    HapticFeedback.heavyImpact();
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(CupertinoIcons.exclamationmark_triangle_fill, color: Colors.white, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Weak Cellular Signal: $dbm dBm (threshold $_alarmThresholdDbm dBm)',
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        backgroundColor: CyberColors.red,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }

  Future<void> _runPingTest() async {
    if (_isPinging) return;
    setState(() {
      _isPinging = true;
      _pingStatus = 'Testing edge responsiveness…';
    });
    final sw = Stopwatch()..start();
    try {
      final res = await http
          .get(Uri.parse('https://1.1.1.1/cdn-cgi/trace'))
          .timeout(const Duration(seconds: 5));
      sw.stop();
      if (!mounted) return;
      if (res.statusCode == 200) {
        setState(() {
          _lastPingMs = sw.elapsedMilliseconds;
          _pingStatus = 'HTTPS round-trip to Cloudflare Edge: ${sw.elapsedMilliseconds} ms';
        });
      } else {
        setState(() => _pingStatus = 'Gateway returned HTTP ${res.statusCode}');
      }
    } catch (_) {
      if (mounted) setState(() => _pingStatus = 'Ping timed out — check network connection');
    } finally {
      if (mounted) setState(() => _isPinging = false);
    }
  }

  // --- GEO MATH ---

  double _distanceMeters(double lat1, double lon1, double lat2, double lon2) {
    const earthRadius = 6371000.0;
    final dLat = (lat2 - lat1) * (pi / 180.0);
    final dLon = (lon2 - lon1) * (pi / 180.0);
    final a = sin(dLat / 2) * sin(dLat / 2) +
        cos(lat1 * (pi / 180.0)) * cos(lat2 * (pi / 180.0)) * sin(dLon / 2) * sin(dLon / 2);
    return earthRadius * 2 * atan2(sqrt(a), sqrt(1 - a));
  }

  double _bearingDeg(double lat1, double lon1, double lat2, double lon2) {
    final dLon = (lon2 - lon1) * (pi / 180.0);
    final y = sin(dLon) * cos(lat2 * (pi / 180.0));
    final x = cos(lat1 * (pi / 180.0)) * sin(lat2 * (pi / 180.0)) -
        sin(lat1 * (pi / 180.0)) * cos(lat2 * (pi / 180.0)) * cos(dLon);
    return (atan2(y, x) * (180.0 / pi) + 360.0) % 360.0;
  }

  String _cardinal(double deg) {
    const dirs = ['N', 'NNE', 'NE', 'ENE', 'E', 'ESE', 'SE', 'SSE', 'S', 'SSW', 'SW', 'WSW', 'W', 'WNW', 'NW', 'NNW'];
    return dirs[((deg + 11.25) % 360 / 22.5).floor()];
  }

  Color _sigColor(int? dbm) {
    if (dbm == null) return CyberColors.textSecondary;
    if (dbm >= -85) return CyberColors.green;
    if (dbm >= -102) return CyberColors.amber;
    return CyberColors.red;
  }

  String _sigGrade(int? dbm) {
    if (dbm == null) return 'NO SIGNAL';
    if (dbm >= -80) return 'EXCELLENT';
    if (dbm >= -92) return 'GOOD';
    if (dbm >= -104) return 'MODERATE';
    return 'WEAK';
  }

  // --- BUILD ---

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: Column(
          children: [
            _buildTopBar(),
            _buildCarrierBanner(),
            if (_locationPermissionDenied || _gpsServiceDisabled || _phonePermissionDenied)
              _buildPermissionBanner(),
            _buildSegmentedTabs(),
            Expanded(
              child: _isLoading
                  ? _buildLoading()
                  : AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      child: switch (_selectedTab) {
                        0 => _buildMapTab(),
                        1 => _buildTelemetryTab(),
                        2 => _buildAzimuthTab(),
                        _ => _buildTowersTab(),
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 12, 6),
      child: CyberScreenHeader(
        title: 'Cellular Radar',
        subtitle: '$_connectionMedium${_countryIso.isNotEmpty ? ' • $_countryIso' : ''}',
        icon: CupertinoIcons.antenna_radiowaves_left_right,
        actions: [
          IconButton(
            onPressed: _showAlarmSettingsDialog,
            icon: Icon(
              _alarmEnabled ? CupertinoIcons.bell_fill : CupertinoIcons.bell_slash_fill,
              color: _alarmEnabled ? CyberColors.amber : CyberColors.textMuted,
              size: 20,
            ),
            tooltip: 'Signal Drop Alert',
          ),
          IconButton(
            onPressed: _initAll,
            icon: const Icon(CupertinoIcons.arrow_clockwise, color: CyberColors.cyan, size: 20),
            tooltip: 'Rescan Cells & GPS',
          ),
        ],
      ),
    );
  }

  Widget _buildCarrierBanner() {
    final dbm = _primaryDbm;
    final sigColor = _sigColor(dbm);
    final serving = _cells.where((c) => c.isRegistered).firstOrNull;
    final bandInfo = serving != null ? serving.bandLabel : (_mccMnc != null ? 'PLMN $_mccMnc' : 'Standby');

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
      child: CyberCard(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        radius: 16,
        borderColor: sigColor.withValues(alpha: 0.25),
        child: Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                color: sigColor,
                shape: BoxShape.circle,
                boxShadow: [BoxShadow(color: sigColor.withValues(alpha: 0.7), blurRadius: 8)],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _operatorName,
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 14),
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '$_networkType • $bandInfo',
                    style: const TextStyle(color: CyberColors.cyan, fontSize: 11, fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            CyberBadge(
              label: dbm != null ? '$dbm dBm' : (_primaryLevel != null ? 'LVL $_primaryLevel/4' : 'NO CELL'),
              color: sigColor,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPermissionBanner() {
    final msg = _gpsServiceDisabled
        ? 'GPS / Location services are turned off. Enable Location to map nearby towers.'
        : 'Location & Phone permissions are needed to read real cell tower IDs (CID/TAC/dBm) from Android.';
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 6, 20, 2),
      child: CyberCard(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        radius: 14,
        borderColor: CyberColors.amber.withValues(alpha: 0.35),
        backgroundColor: CyberColors.amber.withValues(alpha: 0.08),
        child: Row(
          children: [
            const Icon(CupertinoIcons.exclamationmark_triangle_fill, color: CyberColors.amber, size: 18),
            const SizedBox(width: 10),
            Expanded(
              child: Text(msg, style: const TextStyle(color: Colors.white70, fontSize: 11)),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: () async {
                if (_gpsServiceDisabled) {
                  await _native.invokeMethod('openLocationSettings');
                } else {
                  await _requestPermissions();
                  if (_locationPermissionDenied) {
                    await openAppSettings();
                  } else {
                    await _initAll();
                  }
                }
              },
              style: TextButton.styleFrom(
                foregroundColor: CyberColors.amber,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              ),
              child: Text(_gpsServiceDisabled ? 'Enable' : 'Allow',
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSegmentedTabs() {
    final items = [
      ('Map', CupertinoIcons.map_fill),
      ('Telemetry', CupertinoIcons.waveform_path_ecg),
      ('Bearing', CupertinoIcons.compass_fill),
      ('Cells (${_cells.length})', CupertinoIcons.antenna_radiowaves_left_right),
    ];

    return Container(
      margin: const EdgeInsets.fromLTRB(20, 8, 20, 6),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
      ),
      child: Row(
        children: List.generate(items.length, (i) {
          final active = _selectedTab == i;
          return Expanded(
            child: GestureDetector(
              onTap: () {
                HapticFeedback.selectionClick();
                setState(() => _selectedTab = i);
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                decoration: BoxDecoration(
                  color: active ? CyberColors.cyan.withValues(alpha: 0.18) : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  border: active ? Border.all(color: CyberColors.cyan.withValues(alpha: 0.45)) : null,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(items[i].$2, size: 13, color: active ? CyberColors.cyan : CyberColors.textSecondary),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        items[i].$1,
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

  // =========================================================================
  // TAB 0: REAL MAP + VERIFIED TOWERS + TIMING ADVANCE RING
  // =========================================================================

  Widget _buildMapTab() {
    final center = _userLocation ?? const lat_lng.LatLng(6.9271, 79.8612);
    final mappedTowers = _cells.where((c) => c.hasCoordinates).toList();
    final active = _selectedTower ?? _cells.where((c) => c.isRegistered).firstOrNull;
    final hasActiveGeo = active != null && active.hasCoordinates && _userLocation != null;

    final double? distMeters = hasActiveGeo
        ? _distanceMeters(_userLocation!.latitude, _userLocation!.longitude, active.latitude!, active.longitude!)
        : null;
    final double? bearing = hasActiveGeo
        ? _bearingDeg(_userLocation!.latitude, _userLocation!.longitude, active.latitude!, active.longitude!)
        : null;
    final taMeters = active?.timingAdvanceMeters;

    final tileUrl = switch (_mapTileStyle) {
      0 => 'https://{s}.basemaps.cartocdn.com/dark_all/{z}/{x}/{y}{r}.png',
      1 => 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
      _ => 'https://{s}.basemaps.cartocdn.com/light_all/{z}/{x}/{y}{r}.png',
    };
    final subdomains = _mapTileStyle == 1 ? const <String>[] : const ['a', 'b', 'c', 'd'];

    return Stack(
      children: [
        Container(
          margin: const EdgeInsets.fromLTRB(16, 4, 16, 84),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: CyberColors.cyan.withValues(alpha: 0.2)),
          ),
          clipBehavior: Clip.antiAlias,
          child: FlutterMap(
            mapController: _mapController,
            options: MapOptions(
              initialCenter: center,
              initialZoom: _userLocation != null ? 14.8 : 11.5,
              minZoom: 5.0,
              maxZoom: 18.5,
            ),
            children: [
              TileLayer(
                urlTemplate: tileUrl,
                subdomains: subdomains,
                userAgentPackageName: 'com.warpshield.vpn',
              ),
              // Timing Advance distance ring around user if tower unmapped or as cross-check
              if (_userLocation != null && taMeters != null)
                CircleLayer(
                  circles: [
                    CircleMarker(
                      point: _userLocation!,
                      radius: taMeters,
                      useRadiusInMeter: true,
                      color: CyberColors.amber.withValues(alpha: 0.06),
                      borderColor: CyberColors.amber.withValues(alpha: 0.55),
                      borderStrokeWidth: 1.5,
                    ),
                  ],
                ),
              // Verified Tower Coverage Circles
              if (mappedTowers.isNotEmpty)
                CircleLayer(
                  circles: mappedTowers.map((t) {
                    final isServing = t.isRegistered || t.cacheKey == active?.cacheKey;
                    final col = isServing ? CyberColors.cyan : CyberColors.violet;
                    return CircleMarker(
                      point: lat_lng.LatLng(t.latitude!, t.longitude!),
                      radius: (t.rangeMeters ?? 350).clamp(120, 2000),
                      useRadiusInMeter: true,
                      color: col.withValues(alpha: 0.10),
                      borderColor: col.withValues(alpha: 0.45),
                      borderStrokeWidth: 1.5,
                    );
                  }).toList(),
                ),
              // Line from user to active mapped tower
              if (hasActiveGeo)
                PolylineLayer(
                  polylines: [
                    Polyline(
                      points: [_userLocation!, lat_lng.LatLng(active.latitude!, active.longitude!)],
                      strokeWidth: 2.5,
                      color: CyberColors.cyan,
                    ),
                  ],
                ),
              MarkerLayer(
                markers: [
                  if (_userLocation != null)
                    Marker(
                      point: _userLocation!,
                      width: 44,
                      height: 44,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: CyberColors.cyan.withValues(alpha: 0.22),
                              border: Border.all(color: CyberColors.cyan.withValues(alpha: 0.6)),
                            ),
                          ),
                          Container(
                            width: 16,
                            height: 16,
                            decoration: BoxDecoration(
                              color: CyberColors.cyan,
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.white, width: 2.5),
                              boxShadow: [BoxShadow(color: CyberColors.cyan.withValues(alpha: 0.9), blurRadius: 8)],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ...mappedTowers.map((t) {
                    final isServing = t.isRegistered || t.cacheKey == active?.cacheKey;
                    final col = isServing ? CyberColors.cyan : CyberColors.violet;
                    return Marker(
                      point: lat_lng.LatLng(t.latitude!, t.longitude!),
                      width: 64,
                      height: 54,
                      child: GestureDetector(
                        onTap: () => _showTowerSheet(t),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(6),
                              decoration: BoxDecoration(
                                color: CyberColors.surface,
                                shape: BoxShape.circle,
                                border: Border.all(color: col, width: 2),
                                boxShadow: [BoxShadow(color: col.withValues(alpha: 0.5), blurRadius: 8)],
                              ),
                              child: Icon(
                                CupertinoIcons.antenna_radiowaves_left_right,
                                color: col,
                                size: 15,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.8),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                '${t.radioType}${t.pci != null ? ' #${t.pci}' : ''}',
                                style: TextStyle(color: col, fontSize: 8, fontWeight: FontWeight.w800),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                ],
              ),
            ],
          ),
        ),

        // TOP HUD
        Positioned(
          top: 14,
          left: 26,
          right: 26,
          child: CyberCard(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            radius: 14,
            child: Row(
              children: [
                Icon(
                  hasActiveGeo ? CupertinoIcons.location_north_fill : CupertinoIcons.antenna_radiowaves_left_right,
                  color: hasActiveGeo ? CyberColors.cyan : CyberColors.amber,
                  size: 16,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        hasActiveGeo
                            ? 'TOWER LOCATED (${active.locationProvider ?? 'OPEN DB'})'
                            : (_cells.isEmpty ? 'NO MODEM CELL DATA' : 'SERVING CELL UNMAPPED IN OPEN DB'),
                        style: const TextStyle(
                          color: CyberColors.textSecondary,
                          fontSize: 9,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.8,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        hasActiveGeo
                            ? '${_formatDistance(distMeters!)} • ${bearing!.toStringAsFixed(0)}° ${_cardinal(bearing)}'
                            : (taMeters != null
                                ? 'Timing Advance ring: ~${taMeters.toStringAsFixed(0)}m radius'
                                : (_cells.isNotEmpty
                                    ? 'CID ${active?.cid ?? '-'} • TAC ${active?.tac ?? '-'}'
                                    : 'GPS active • insert SIM / enable mobile radio')),
                        style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                CyberBadge(
                  label: _userLocation != null
                      ? 'GPS ±${(_gpsAccuracy ?? 0).toStringAsFixed(0)}m'
                      : 'NO GPS',
                  color: _userLocation != null ? CyberColors.green : CyberColors.amber,
                ),
              ],
            ),
          ),
        ),

        // MAP CONTROLS
        Positioned(
          bottom: 98,
          right: 26,
          child: Column(
            children: [
              _mapFab('layer', CupertinoIcons.layers_fill, () {
                setState(() => _mapTileStyle = (_mapTileStyle + 1) % 3);
              }),
              const SizedBox(height: 8),
              _mapFab('zin', Icons.add, () {
                _mapController.move(_mapController.camera.center, _mapController.camera.zoom + 1.0);
              }),
              const SizedBox(height: 8),
              _mapFab('zout', Icons.remove, () {
                _mapController.move(_mapController.camera.center, _mapController.camera.zoom - 1.0);
              }),
              const SizedBox(height: 8),
              FloatingActionButton(
                heroTag: 'recenter_gps',
                mini: false,
                backgroundColor: CyberColors.cyan,
                onPressed: () async {
                  HapticFeedback.lightImpact();
                  await _determineUserPosition();
                  if (_userLocation != null) {
                    _mapController.move(_userLocation!, 15.5);
                  }
                },
                child: _isLocating
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(color: Colors.black, strokeWidth: 2),
                      )
                    : const Icon(CupertinoIcons.location_fill, color: Colors.black, size: 22),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _mapFab(String tag, IconData icon, VoidCallback onTap) {
    return FloatingActionButton.small(
      heroTag: tag,
      backgroundColor: CyberColors.surfaceRaised,
      onPressed: onTap,
      child: Icon(icon, color: Colors.white, size: 18),
    );
  }

  String _formatDistance(double meters) {
    if (meters >= 1000) return '${(meters / 1000).toStringAsFixed(2)} km';
    return '${meters.toStringAsFixed(0)} m';
  }

  // =========================================================================
  // TAB 1: REAL RF TELEMETRY & SIGNAL GRAPH
  // =========================================================================

  Widget _buildTelemetryTab() {
    final dbm = _primaryDbm;
    final sigColor = _sigColor(dbm);
    final active = _selectedTower ?? _cells.where((c) => c.isRegistered).firstOrNull;
    final progress = dbm == null ? 0.0 : ((dbm + 125) / 65.0).clamp(0.0, 1.0);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 6, 20, 100),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CyberCard(
            borderColor: sigColor.withValues(alpha: 0.3),
            glow: true,
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'MEASURED RF SIGNAL',
                      style: TextStyle(color: CyberColors.textSecondary, fontSize: 10, fontWeight: FontWeight.w800, letterSpacing: 1.2),
                    ),
                    CyberBadge(label: _sigGrade(dbm), color: sigColor),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(
                      dbm != null ? '$dbm' : '--',
                      style: TextStyle(color: sigColor, fontSize: 50, fontWeight: FontWeight.w900),
                    ),
                    const SizedBox(width: 6),
                    const Text('dBm', style: TextStyle(color: CyberColors.textSecondary, fontSize: 16, fontWeight: FontWeight.w700)),
                  ],
                ),
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: progress,
                    backgroundColor: Colors.white10,
                    valueColor: AlwaysStoppedAnimation<Color>(sigColor),
                    minHeight: 8,
                  ),
                ),
                const SizedBox(height: 8),
                const Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('-125 dBm', style: TextStyle(color: CyberColors.textMuted, fontSize: 10)),
                    Text('-90 dBm', style: TextStyle(color: CyberColors.textMuted, fontSize: 10)),
                    Text('-60 dBm', style: TextStyle(color: CyberColors.textMuted, fontSize: 10)),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),

          // Live measured chart
          CyberCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Row(
                      children: [
                        Icon(CupertinoIcons.graph_square_fill, color: CyberColors.cyan, size: 16),
                        SizedBox(width: 8),
                        Text('LIVE SIGNAL HISTORY', style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w800)),
                      ],
                    ),
                    Text('${_signalHistory.length} samples', style: const TextStyle(color: CyberColors.textMuted, fontSize: 10)),
                  ],
                ),
                const SizedBox(height: 16),
                SizedBox(
                  height: 130,
                  child: _signalHistory.length < 2
                      ? const Center(
                          child: Text(
                            'Waiting for real modem dBm samples…',
                            style: TextStyle(color: CyberColors.textMuted, fontSize: 12),
                          ),
                        )
                      : LineChart(
                          LineChartData(
                            gridData: FlGridData(
                              show: true,
                              drawVerticalLine: false,
                              horizontalInterval: 15,
                              getDrawingHorizontalLine: (_) =>
                                  FlLine(color: Colors.white.withValues(alpha: 0.05), strokeWidth: 1),
                            ),
                            titlesData: FlTitlesData(
                              leftTitles: AxisTitles(
                                sideTitles: SideTitles(
                                  showTitles: true,
                                  reservedSize: 34,
                                  interval: 20,
                                  getTitlesWidget: (v, _) =>
                                      Text('${v.toInt()}', style: const TextStyle(color: CyberColors.textMuted, fontSize: 9)),
                                ),
                              ),
                              bottomTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                              rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                              topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                            ),
                            borderData: FlBorderData(show: false),
                            minY: -125,
                            maxY: -60,
                            lineBarsData: [
                              LineChartBarData(
                                spots: _signalHistory,
                                isCurved: true,
                                color: sigColor,
                                barWidth: 2.5,
                                isStrokeCapRound: true,
                                dotData: const FlDotData(show: false),
                                belowBarData: BarAreaData(show: true, color: sigColor.withValues(alpha: 0.14)),
                              ),
                            ],
                          ),
                        ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),

          // Gateway Ping
          CyberCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(CupertinoIcons.speedometer, color: CyberColors.amber, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _lastPingMs != null ? 'Edge Latency (${_lastPingMs}ms)' : 'Gateway Latency Test',
                        style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
                      ),
                    ),
                    ElevatedButton.icon(
                      onPressed: _isPinging ? null : _runPingTest,
                      icon: _isPinging
                          ? const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black))
                          : const Icon(CupertinoIcons.play_fill, size: 12),
                      label: Text(_isPinging ? 'Testing' : 'Ping Test'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: CyberColors.cyan,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        textStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 11),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(_pingStatus, style: const TextStyle(color: CyberColors.textSecondary, fontSize: 12)),
              ],
            ),
          ),
          const SizedBox(height: 18),

          const CyberSectionHeader(title: 'Radio Access Parameters'),
          const SizedBox(height: 10),
          GridView.count(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            crossAxisCount: 2,
            crossAxisSpacing: 10,
            mainAxisSpacing: 10,
            childAspectRatio: 2.05,
            children: [
              _metricTile('RSRP', active?.rsrp != null ? '${active!.rsrp} dBm' : 'N/A', CupertinoIcons.bolt_fill, CyberColors.cyan),
              _metricTile('RSRQ', active?.rsrq != null ? '${active!.rsrq} dB' : 'N/A', CupertinoIcons.waveform, CyberColors.green),
              _metricTile('SINR', active?.sinr != null ? '${active!.sinr} dB' : 'N/A', CupertinoIcons.antenna_radiowaves_left_right, CyberColors.violet),
              _metricTile('ASU', active?.asu != null ? '${active!.asu}' : 'N/A', CupertinoIcons.chart_bar_alt_fill, CyberColors.amber),
              _metricTile('CELL ID (CID)', active?.cid != null ? '${active!.cid}' : 'N/A', CupertinoIcons.number_square_fill, Colors.white70),
              _metricTile('TAC / LAC', active?.tac != null ? '${active!.tac}' : 'N/A', CupertinoIcons.square_grid_2x2_fill, Colors.white70),
              _metricTile('PCI / PSC', active?.pci != null ? '${active!.pci}' : 'N/A', CupertinoIcons.tag_fill, Colors.white70),
              _metricTile(
                'TIMING ADVANCE',
                active?.timingAdvance != null
                    ? 'TA ${active!.timingAdvance} (~${active.timingAdvanceMeters!.toStringAsFixed(0)}m)'
                    : 'N/A',
                CupertinoIcons.timer,
                CyberColors.cyan,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _metricTile(String title, String val, IconData icon, Color iconColor) {
    return CyberCard(
      padding: const EdgeInsets.all(12),
      radius: 14,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            children: [
              Icon(icon, size: 12, color: iconColor),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(color: CyberColors.textMuted, fontSize: 9, fontWeight: FontWeight.w800),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const Spacer(),
          Text(val, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }

  // =========================================================================
  // TAB 2: AZIMUTH BEARING TO REAL TOWER
  // =========================================================================

  Widget _buildAzimuthTab() {
    final active = _selectedTower ?? _cells.where((c) => c.isRegistered).firstOrNull;
    final hasGeo = active != null && active.hasCoordinates && _userLocation != null;

    if (!hasGeo) {
      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 100),
        child: CyberCard(
          padding: const EdgeInsets.all(24),
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: CyberColors.amber.withValues(alpha: 0.14),
                ),
                child: const Icon(CupertinoIcons.compass, color: CyberColors.amber, size: 42),
              ),
              const SizedBox(height: 16),
              Text(
                active == null ? 'No Cellular Tower Detected' : 'Tower Coordinates Not in Open DB',
                style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w800),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                active == null
                    ? 'Android did not report any active SIM/modem cells. Ensure Location & Phone permissions are granted and mobile radio is on.'
                    : 'Serving Cell ${active.displayName} (MCC ${active.mcc ?? '-'}, MNC ${active.mnc ?? '-'}, TAC ${active.tac ?? '-'}) has not been mapped in BeaconDB / OpenCellDB yet, so exact bearing cannot be computed honestly.',
                style: const TextStyle(color: CyberColors.textSecondary, fontSize: 12, height: 1.5),
                textAlign: TextAlign.center,
              ),
              if (active?.timingAdvanceMeters != null) ...[
                const SizedBox(height: 16),
                CyberBadge(
                  label: 'TIMING ADVANCE ESTIMATE: ~${active!.timingAdvanceMeters!.toStringAsFixed(0)}m',
                  color: CyberColors.cyan,
                ),
              ],
            ],
          ),
        ),
      );
    }

    final bearing = _bearingDeg(_userLocation!.latitude, _userLocation!.longitude, active.latitude!, active.longitude!);
    final distM = _distanceMeters(_userLocation!.latitude, _userLocation!.longitude, active.latitude!, active.longitude!);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 100),
      child: Column(
        children: [
          CyberCard(
            borderColor: CyberColors.cyan.withValues(alpha: 0.25),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(color: CyberColors.cyan.withValues(alpha: 0.14), shape: BoxShape.circle),
                  child: const Icon(CupertinoIcons.compass_fill, color: CyberColors.cyan, size: 26),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(active.displayName, style: const TextStyle(color: CyberColors.textSecondary, fontSize: 10, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 2),
                      Text(
                        'Bearing ${bearing.toStringAsFixed(1)}° ${_cardinal(bearing)}',
                        style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w800),
                      ),
                      Text(
                        'Resolved via ${active.locationProvider ?? 'Open DB'} • ${_formatDistance(distM)} away',
                        style: const TextStyle(color: CyberColors.textSecondary, fontSize: 11),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 28),
          SizedBox(
            width: 250,
            height: 250,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Container(
                  width: 244,
                  height: 244,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: CyberColors.cyan.withValues(alpha: 0.25), width: 2),
                  ),
                ),
                for (final r in [90.0, 160.0])
                  Container(
                    width: r,
                    height: r,
                    decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.white.withValues(alpha: 0.06))),
                  ),
                const Positioned(top: 8, child: Text('N', style: TextStyle(color: CyberColors.cyan, fontWeight: FontWeight.w900, fontSize: 13))),
                const Positioned(bottom: 8, child: Text('S', style: TextStyle(color: Colors.white54, fontWeight: FontWeight.bold, fontSize: 12))),
                const Positioned(left: 10, child: Text('W', style: TextStyle(color: Colors.white54, fontWeight: FontWeight.bold, fontSize: 12))),
                const Positioned(right: 10, child: Text('E', style: TextStyle(color: Colors.white54, fontWeight: FontWeight.bold, fontSize: 12))),
                Transform.rotate(
                  angle: bearing * (pi / 180.0),
                  child: Column(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: CyberColors.cyan,
                          shape: BoxShape.circle,
                          boxShadow: [BoxShadow(color: CyberColors.cyan.withValues(alpha: 0.7), blurRadius: 12)],
                        ),
                        child: const Icon(CupertinoIcons.antenna_radiowaves_left_right, size: 15, color: Colors.black),
                      ),
                      Container(width: 2, height: 86, color: CyberColors.cyan.withValues(alpha: 0.7)),
                      const SizedBox(height: 86),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: CyberColors.surface,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2),
                  ),
                  child: const Icon(CupertinoIcons.device_phone_portrait, color: Colors.white, size: 18),
                ),
              ],
            ),
          ),
          const SizedBox(height: 28),
          CyberCard(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                _statCol('DISTANCE', _formatDistance(distM)),
                _statCol('AZIMUTH', '${bearing.toStringAsFixed(0)}°'),
                _statCol('RADIO', active.radioType),
                _statCol('GPS ACC', '±${(_gpsAccuracy ?? 0).toStringAsFixed(0)}m'),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statCol(String label, String val) {
    return Column(
      children: [
        Text(label, style: const TextStyle(color: CyberColors.textMuted, fontSize: 9, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        Text(val, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w800)),
      ],
    );
  }

  // =========================================================================
  // TAB 3: REAL MODEM CELLS LIST
  // =========================================================================

  Widget _buildTowersTab() {
    if (_cells.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: CyberCard(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(CupertinoIcons.antenna_radiowaves_left_right, color: CyberColors.textMuted, size: 36),
                const SizedBox(height: 12),
                const Text('No Cell Towers Reported', style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                Text(
                  _simOperatorName.isEmpty
                      ? 'No active SIM/cellular cells found on this device.'
                      : 'SIM ($_simOperatorName) detected, waiting for modem cell info.',
                  style: const TextStyle(color: CyberColors.textSecondary, fontSize: 12),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 14),
                ElevatedButton(
                  onPressed: _initAll,
                  style: ElevatedButton.styleFrom(backgroundColor: CyberColors.cyan, foregroundColor: Colors.black),
                  child: const Text('Rescan', style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(20, 6, 20, 100),
      itemCount: _cells.length,
      itemBuilder: (context, index) {
        final t = _cells[index];
        final isServing = t.isRegistered;
        final col = isServing ? CyberColors.cyan : CyberColors.violet;
        final dist = (t.hasCoordinates && _userLocation != null)
            ? _formatDistance(_distanceMeters(_userLocation!.latitude, _userLocation!.longitude, t.latitude!, t.longitude!))
            : null;

        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: CyberCard(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            radius: 16,
            borderColor: isServing ? CyberColors.cyan.withValues(alpha: 0.4) : null,
            onTap: () => _showTowerSheet(t),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: col.withValues(alpha: 0.16),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(CupertinoIcons.antenna_radiowaves_left_right, color: col, size: 18),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(t.displayName,
                                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13),
                                overflow: TextOverflow.ellipsis),
                          ),
                          if (isServing) const CyberBadge(label: 'SERVING', color: CyberColors.cyan),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${t.bandLabel}${t.pci != null ? ' • PCI ${t.pci}' : ''}${t.tac != null ? ' • TAC ${t.tac}' : ''}',
                        style: const TextStyle(color: CyberColors.textSecondary, fontSize: 11),
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        dist != null
                            ? '$dist away (${t.locationProvider})'
                            : (t.timingAdvanceMeters != null
                                ? 'TA ~${t.timingAdvanceMeters!.toStringAsFixed(0)}m'
                                : 'Location unmapped in Open DB'),
                        style: TextStyle(
                          color: dist != null ? CyberColors.green : CyberColors.textMuted,
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      t.dbm != null ? '${t.dbm} dBm' : '--',
                      style: TextStyle(color: _sigColor(t.dbm), fontWeight: FontWeight.w800, fontSize: 12),
                    ),
                    const SizedBox(height: 4),
                    const Icon(CupertinoIcons.chevron_right, color: CyberColors.textMuted, size: 14),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showTowerSheet(RealCellTower t) {
    final dist = (t.hasCoordinates && _userLocation != null)
        ? _formatDistance(_distanceMeters(_userLocation!.latitude, _userLocation!.longitude, t.latitude!, t.longitude!))
        : null;
    final bearing = (t.hasCoordinates && _userLocation != null)
        ? _bearingDeg(_userLocation!.latitude, _userLocation!.longitude, t.latitude!, t.longitude!)
        : null;

    showModalBottomSheet(
      context: context,
      backgroundColor: CyberColors.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(20, 16, 20, MediaQuery.of(ctx).viewInsets.bottom + 28),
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
                      Text(t.displayName, style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w800)),
                      Text('${t.radioType} • ${t.isRegistered ? 'Serving Cell' : 'Neighbor Cell'}',
                          style: const TextStyle(color: CyberColors.cyan, fontSize: 12)),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(ctx),
                  icon: const Icon(CupertinoIcons.xmark_circle_fill, color: Colors.white38),
                ),
              ],
            ),
            const SizedBox(height: 14),
            CyberCard(
              padding: const EdgeInsets.all(14),
              radius: 16,
              child: Column(
                children: [
                  _sheetRow('Carrier / PLMN', '$_operatorName (${t.mcc ?? '-'}-${t.mnc ?? '-'})'),
                  const Divider(color: Colors.white10),
                  _sheetRow('Band / Channel', t.bandLabel),
                  const Divider(color: Colors.white10),
                  _sheetRow('Cell ID (CID / NCI)', '${t.cid ?? 'N/A'}'),
                  const Divider(color: Colors.white10),
                  _sheetRow('TAC / LAC', '${t.tac ?? 'N/A'}'),
                  const Divider(color: Colors.white10),
                  _sheetRow('PCI / PSC', '${t.pci ?? 'N/A'}'),
                  const Divider(color: Colors.white10),
                  _sheetRow('Signal', '${t.dbm ?? 'N/A'} dBm${t.rsrp != null ? ' (RSRP ${t.rsrp})' : ''}'),
                  if (t.timingAdvanceMeters != null) ...[
                    const Divider(color: Colors.white10),
                    _sheetRow('Timing Advance', 'TA ${t.timingAdvance} (~${t.timingAdvanceMeters!.toStringAsFixed(0)} m)'),
                  ],
                  if (t.hasCoordinates) ...[
                    const Divider(color: Colors.white10),
                    _sheetRow('Distance / Bearing', '${dist ?? '-'} • ${bearing?.toStringAsFixed(0) ?? '-'}° ${bearing != null ? _cardinal(bearing) : ''}'),
                    const Divider(color: Colors.white10),
                    _sheetRow('Coordinates (${t.locationProvider})', '${t.latitude!.toStringAsFixed(5)}, ${t.longitude!.toStringAsFixed(5)}'),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      final txt = t.hasCoordinates
                          ? '${t.latitude},${t.longitude}'
                          : 'MCC:${t.mcc} MNC:${t.mnc} TAC:${t.tac} CID:${t.cid}';
                      Navigator.pop(ctx);
                      SafeClipboard.copySensitive(
                        context,
                        text: txt,
                        label: t.hasCoordinates ? 'Tower GPS' : 'Cell ID',
                      );
                    },
                    icon: const Icon(CupertinoIcons.doc_on_clipboard, size: 16),
                    label: Text(t.hasCoordinates ? 'Copy GPS' : 'Copy Cell ID'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Colors.white24),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ),
                if (t.hasCoordinates) ...[
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: () {
                        setState(() {
                          _selectedTower = t;
                          _selectedTab = 0;
                        });
                        Navigator.pop(ctx);
                        Future.delayed(const Duration(milliseconds: 120), () {
                          try {
                            _mapController.move(lat_lng.LatLng(t.latitude!, t.longitude!), 15.8);
                          } catch (_) {}
                        });
                      },
                      icon: const Icon(CupertinoIcons.location_fill, size: 16),
                      label: const Text('Show on Map'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: CyberColors.cyan,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _sheetRow(String k, String v) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(k, style: const TextStyle(color: CyberColors.textSecondary, fontSize: 12)),
          const SizedBox(width: 12),
          Flexible(
            child: Text(v,
                style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
                textAlign: TextAlign.end,
                overflow: TextOverflow.ellipsis),
          ),
        ],
      ),
    );
  }

  void _showAlarmSettingsDialog() {
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          backgroundColor: CyberColors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: Colors.white12),
          ),
          title: const Row(
            children: [
              Icon(CupertinoIcons.bell_fill, color: CyberColors.amber, size: 20),
              SizedBox(width: 8),
              Text('Signal Drop Alert', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Alert when signal drops', style: TextStyle(color: Colors.white, fontSize: 13)),
                value: _alarmEnabled,
                activeThumbColor: CyberColors.amber,
                onChanged: (v) {
                  setState(() => _alarmEnabled = v);
                  setDialog(() {});
                },
              ),
              const SizedBox(height: 8),
              const Text('Threshold (dBm):', style: TextStyle(color: CyberColors.textSecondary, fontSize: 12)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [-95, -102, -108, -114].map((t) {
                  final sel = _alarmThresholdDbm == t;
                  return ChoiceChip(
                    label: Text('$t dBm'),
                    selected: sel,
                    selectedColor: CyberColors.amber,
                    backgroundColor: CyberColors.surfaceRaised,
                    labelStyle: TextStyle(
                      color: sel ? Colors.black : Colors.white70,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                    onSelected: (ok) {
                      if (ok) {
                        setState(() => _alarmThresholdDbm = t);
                        setDialog(() {});
                      }
                    },
                  );
                }).toList(),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Done', style: TextStyle(color: CyberColors.cyan, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLoading() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const SizedBox(
            width: 56,
            height: 56,
            child: CircularProgressIndicator(color: CyberColors.cyan, strokeWidth: 3),
          ),
          const SizedBox(height: 18),
          const Text('Reading Cellular Modem & GPS…', style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          const Text('Querying serving cells and open tower geolocation', style: TextStyle(color: CyberColors.textSecondary, fontSize: 12)),
        ],
      ).animate().fadeIn(),
    );
  }
}
