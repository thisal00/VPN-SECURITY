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
      'NR' => '5G NR Tower',
      'LTE' => '4G LTE Tower',
      'WCDMA' => '3G Tower',
      'GSM' => '2G BTS',
      _ => 'Cell Tower',
    };
    return cid != null ? '$tech #$cid' : (pci != null ? '$tech PCI $pci' : tech);
  }

  String get bandLabel {
    if (bands.isNotEmpty) {
      final b = bands.map((e) => radioType == 'NR' ? 'n$e' : 'B$e').join(', ');
      return arfcn != null ? '$b (CH $arfcn)' : b;
    }
    if (arfcn != null) return 'CH $arfcn';
    return radioType;
  }

  double? get timingAdvanceMeters {
    if (timingAdvance == null || timingAdvance! < 0) return null;
    final step = radioType == 'GSM' ? 554.0 : 78.12;
    return (timingAdvance! * step).clamp(78.0, 50000.0);
  }

  /// Urban RF path-loss radius estimate from measured dBm when TA is unavailable.
  double? get estimatedSignalRadiusMeters {
    if (timingAdvanceMeters != null) return timingAdvanceMeters;
    final d = dbm;
    if (d == null || d >= 0) return null;
    // Approximate urban macro-cell distance curve: -65 dBm ≈ 140m, -85 dBm ≈ 500m, -105 dBm ≈ 1800m
    final exp = ((-d - 58).clamp(4, 65)) / 18.0;
    return (110.0 * pow(2.1, exp)).clamp(120.0, 6000.0);
  }
}

class _CachedTowerGeo {
  final double? lat;
  final double? lon;
  final double? range;
  final String? provider;
  const _CachedTowerGeo({this.lat, this.lon, this.range, this.provider});
}

class _RfSnapshot {
  final String operatorName;
  final String simOperatorName;
  final String networkType;
  final String countryIso;
  final String? mccMnc;
  final int? primaryDbm;
  final int? primaryLevel;
  final List<RealCellTower> cells;
  final RealCellTower? selectedTower;
  final List<FlSpot> history;

  const _RfSnapshot({
    this.operatorName = 'Detecting Carrier…',
    this.simOperatorName = '',
    this.networkType = 'Unknown',
    this.countryIso = '',
    this.mccMnc,
    this.primaryDbm,
    this.primaryLevel,
    this.cells = const [],
    this.selectedTower,
    this.history = const [],
  });
}

class CellularTrackerScreen extends StatefulWidget {
  const CellularTrackerScreen({super.key});

  @override
  State<CellularTrackerScreen> createState() => _CellularTrackerScreenState();
}

class _CellularTrackerScreenState extends State<CellularTrackerScreen> with TickerProviderStateMixin {
  static const _native = MethodChannel('com.warpshield.vpn/native');
  static const _sensorStream = EventChannel('com.warpshield.vpn/sensors');
  static final Map<String, _CachedTowerGeo> _geoCache = {};

  int _selectedTab = 0; // 0: Map, 1: Telemetry, 2: Compass, 3: Towers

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
  String _pingStatus = 'Tap Ping Test to check cellular/edge latency';

  // Map & smooth animation (isolated from 3s telemetry rebuilds!)
  lat_lng.LatLng? _userLocation;
  double? _gpsAccuracy;
  lat_lng.LatLng? _trilateratedCenter;
  double? _trilateratedAccuracy;
  final MapController _mapController = MapController();
  int _mapTileStyle = 0;
  AnimationController? _mapAnim;

  // Live RF state pushed via ValueNotifier so FlutterMap stays 60fps smooth
  final ValueNotifier<_RfSnapshot> _rf = ValueNotifier(const _RfSnapshot());
  final List<FlSpot> _historyBuf = [];
  int _sampleIdx = 0;
  String _connectionMedium = 'Checking…';
  Timer? _pollTimer;

  // Compass heading from native rotation vector
  StreamSubscription<dynamic>? _compassSub;
  final ValueNotifier<double?> _phoneHeading = ValueNotifier(null);
  bool _alignedHapticSent = false;

  @override
  void initState() {
    super.initState();
    _initAll();
    _pollTimer = Timer.periodic(const Duration(seconds: 3), (_) => _refreshCellTelemetry());
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _compassSub?.cancel();
    _mapAnim?.dispose();
    _rf.dispose();
    _phoneHeading.dispose();
    super.dispose();
  }

  void _setTab(int i) {
    HapticFeedback.selectionClick();
    setState(() => _selectedTab = i);
    if (i == 2) {
      _startCompass();
    } else {
      _compassSub?.cancel();
      _compassSub = null;
    }
  }

  void _startCompass() {
    if (_compassSub != null) return;
    _compassSub = _sensorStream.receiveBroadcastStream().listen((event) {
      if (event is Map) {
        final h = (event['heading'] as num?)?.toDouble();
        if (h != null) _phoneHeading.value = h;
      }
    }, onError: (_) {});
  }

  void _animatedMapMove(lat_lng.LatLng dest, double zoom) {
    _mapAnim?.dispose();
    final startLat = _mapController.camera.center.latitude;
    final startLon = _mapController.camera.center.longitude;
    final startZoom = _mapController.camera.zoom;

    final ctrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 520));
    _mapAnim = ctrl;
    final curve = CurvedAnimation(parent: ctrl, curve: Curves.easeOutCubic);
    ctrl.addListener(() {
      final t = curve.value;
      _mapController.move(
        lat_lng.LatLng(
          startLat + (dest.latitude - startLat) * t,
          startLon + (dest.longitude - startLon) * t,
        ),
        startZoom + (zoom - startZoom) * t,
      );
    });
    ctrl.addStatusListener((s) {
      if (s == AnimationStatus.completed) {
        ctrl.dispose();
        if (_mapAnim == ctrl) _mapAnim = null;
      }
    });
    ctrl.forward();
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
    if (!loc.isGranted) loc = await Permission.locationWhenInUse.request();
    var phone = await Permission.phone.status;
    if (!phone.isGranted) phone = await Permission.phone.request();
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

  Future<void> _determineUserPosition({bool animateTo = false}) async {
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
      final next = lat_lng.LatLng(pos.latitude, pos.longitude);
      setState(() {
        _userLocation = next;
        _gpsAccuracy = pos.accuracy;
        _locationPermissionDenied = false;
      });
      if (animateTo) {
        _animatedMapMove(next, 15.6);
      }
    } catch (_) {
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

      parsed.sort((a, b) {
        if (a.isRegistered != b.isRegistered) return a.isRegistered ? -1 : 1;
        return (b.dbm ?? -150).compareTo(a.dbm ?? -150);
      });

      final serving = parsed.where((c) => c.isRegistered).firstOrNull ?? parsed.firstOrNull;
      final measuredDbm = serving?.dbm ?? fallbackDbm;

      if (measuredDbm != null && measuredDbm < 0 && measuredDbm > -150) {
        _historyBuf.add(FlSpot(_sampleIdx.toDouble(), measuredDbm.toDouble()));
        _sampleIdx++;
        if (_historyBuf.length > 30) _historyBuf.removeAt(0);
      }

      final prevSel = _rf.value.selectedTower;
      final nextSel = (prevSel != null && parsed.any((c) => c.cacheKey == prevSel.cacheKey))
          ? parsed.firstWhere((c) => c.cacheKey == prevSel.cacheKey)
          : serving;

      _rf.value = _RfSnapshot(
        operatorName: opName.isNotEmpty ? opName : (simOp.isNotEmpty ? simOp : 'No Cellular Carrier'),
        simOperatorName: simOp,
        networkType: (netType != null && netType.isNotEmpty) ? netType : _rf.value.networkType,
        countryIso: country,
        mccMnc: netOp.isNotEmpty ? netOp : null,
        primaryDbm: measuredDbm,
        primaryLevel: serving?.level ?? fallbackLevel,
        cells: parsed,
        selectedTower: nextSel,
        history: List.of(_historyBuf),
      );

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

  Future<void> _resolveTowerCoordinates(List<RealCellTower> towers) async {
    final pending = towers.where((t) => t.canLookup && !_geoCache.containsKey(t.cacheKey)).take(6).toList();
    if (pending.isNotEmpty) {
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
    }

    // Multi-tower trilateration query if multiple cells exist
    final lookupable = towers.where((t) => t.canLookup).toList();
    if (lookupable.length >= 2 && _trilateratedCenter == null) {
      try {
        final payload = lookupable
            .map((t) => {
                  'radioType': switch (t.radioType) {
                    'NR' => 'nr',
                    'WCDMA' => 'wcdma',
                    'GSM' => 'gsm',
                    _ => 'lte',
                  },
                  'mobileCountryCode': int.parse(t.mcc!),
                  'mobileNetworkCode': int.parse(t.mnc!),
                  'locationAreaCode': t.tac!,
                  'cellId': t.cid!,
                  if (t.dbm != null) 'signalStrength': t.dbm,
                })
            .toList();
        final res = await http
            .post(
              Uri.parse('https://api.beacondb.net/v1/geolocate'),
              headers: const {'Content-Type': 'application/json'},
              body: jsonEncode({'considerIp': false, 'cellTowers': payload}),
            )
            .timeout(const Duration(seconds: 5));
        if (res.statusCode == 200) {
          final d = jsonDecode(res.body) as Map<String, dynamic>;
          final loc = d['location'] as Map<String, dynamic>?;
          final lat = (loc?['lat'] as num?)?.toDouble();
          final lon = (loc?['lng'] as num?)?.toDouble();
          if (lat != null && lon != null && mounted) {
            setState(() {
              _trilateratedCenter = lat_lng.LatLng(lat, lon);
              _trilateratedAccuracy = (d['accuracy'] as num?)?.toDouble();
            });
          }
        }
      } catch (_) {}
    }

    if (mounted) {
      // Refresh snapshot notifier so markers appear smoothly
      final cur = _rf.value;
      _rf.value = _RfSnapshot(
        operatorName: cur.operatorName,
        simOperatorName: cur.simOperatorName,
        networkType: cur.networkType,
        countryIso: cur.countryIso,
        mccMnc: cur.mccMnc,
        primaryDbm: cur.primaryDbm,
        primaryLevel: cur.primaryLevel,
        cells: List.of(cur.cells),
        selectedTower: cur.selectedTower,
        history: cur.history,
      );
      setState(() {});
    }
  }

  Future<_CachedTowerGeo> _lookupCellGeo(RealCellTower tower) async {
    final mcc = int.tryParse(tower.mcc ?? '');
    final mnc = int.tryParse(tower.mnc ?? '');
    if (mcc == null || mnc == null || tower.tac == null || tower.cid == null) {
      return const _CachedTowerGeo();
    }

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
          .timeout(const Duration(seconds: 4));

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

    try {
      final uri = Uri.parse(
        'https://api.mylnikov.org/geolocation/cell?v=1.1&data=open&mcc=$mcc&mnc=$mnc&lac=${tower.tac}&cellid=${tower.cid}',
      );
      final res = await http.get(uri).timeout(const Duration(seconds: 3));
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
        content: Text('Weak Cellular Signal: $dbm dBm (below $_alarmThresholdDbm dBm)',
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
        backgroundColor: CyberColors.red,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _runPingTest() async {
    if (_isPinging) return;
    setState(() {
      _isPinging = true;
      _pingStatus = 'Measuring edge latency…';
    });
    final sw = Stopwatch()..start();
    try {
      final res = await http.get(Uri.parse('https://1.1.1.1/cdn-cgi/trace')).timeout(const Duration(seconds: 5));
      sw.stop();
      if (!mounted) return;
      if (res.statusCode == 200) {
        setState(() {
          _lastPingMs = sw.elapsedMilliseconds;
          _pingStatus = 'Cloudflare Edge round-trip: ${sw.elapsedMilliseconds} ms';
        });
      } else {
        setState(() => _pingStatus = 'Gateway returned HTTP ${res.statusCode}');
      }
    } catch (_) {
      if (mounted) setState(() => _pingStatus = 'Ping timed out — check mobile data');
    } finally {
      if (mounted) setState(() => _isPinging = false);
    }
  }

  double _distanceMeters(double lat1, double lon1, double lat2, double lon2) {
    const r = 6371000.0;
    final dLat = (lat2 - lat1) * (pi / 180.0);
    final dLon = (lon2 - lon1) * (pi / 180.0);
    final a = sin(dLat / 2) * sin(dLat / 2) +
        cos(lat1 * (pi / 180.0)) * cos(lat2 * (pi / 180.0)) * sin(dLon / 2) * sin(dLon / 2);
    return r * 2 * atan2(sqrt(a), sqrt(1 - a));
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

  String _friendlyVerdict(int? dbm) {
    if (dbm == null) return 'Waiting for SIM / cellular signal';
    if (dbm >= -80) return 'Excellent • Ideal for HD calls, 4K & fast VPN';
    if (dbm >= -92) return 'Good • Smooth browsing & reliable tunnel';
    if (dbm >= -104) return 'Moderate • May fluctuate indoors';
    return 'Weak Signal • Move near window or switch to Wi-Fi';
  }

  String _formatDistance(double meters) =>
      meters >= 1000 ? '${(meters / 1000).toStringAsFixed(2)} km' : '${meters.toStringAsFixed(0)} m';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: Column(
          children: [
            _buildTopBar(),
            ValueListenableBuilder<_RfSnapshot>(
              valueListenable: _rf,
              builder: (_, snap, _) => _buildCarrierBanner(snap),
            ),
            if (_locationPermissionDenied || _gpsServiceDisabled || _phonePermissionDenied)
              _buildPermissionBanner(),
            _buildSegmentedTabs(),
            Expanded(
              child: _isLoading
                  ? _buildLoading()
                  : IndexedStack(
                      index: _selectedTab,
                      children: [
                        _buildMapTab(),
                        ValueListenableBuilder<_RfSnapshot>(
                          valueListenable: _rf,
                          builder: (_, snap, _) => _buildTelemetryTab(snap),
                        ),
                        ValueListenableBuilder<_RfSnapshot>(
                          valueListenable: _rf,
                          builder: (_, snap, _) => _buildAzimuthTab(snap),
                        ),
                        ValueListenableBuilder<_RfSnapshot>(
                          valueListenable: _rf,
                          builder: (_, snap, _) => _buildTowersTab(snap),
                        ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 12, 4),
      child: ValueListenableBuilder<_RfSnapshot>(
        valueListenable: _rf,
        builder: (_, snap, _) => CyberScreenHeader(
          title: 'Cellular Radar',
          subtitle: '$_connectionMedium${snap.countryIso.isNotEmpty ? ' • ${snap.countryIso}' : ''}',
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
      ),
    );
  }

  Widget _buildCarrierBanner(_RfSnapshot snap) {
    final dbm = snap.primaryDbm;
    final sigColor = _sigColor(dbm);
    final bars = dbm == null ? 0 : (dbm >= -80 ? 5 : dbm >= -90 ? 4 : dbm >= -100 ? 3 : dbm >= -110 ? 2 : 1);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
      child: CyberCard(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        radius: 16,
        borderColor: sigColor.withValues(alpha: 0.25),
        child: Row(
          children: [
            // 5-bar signal meter
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: List.generate(5, (i) {
                final on = i < bars;
                return Container(
                  width: 3.5,
                  height: 6.0 + i * 3.0,
                  margin: const EdgeInsets.only(right: 2.5),
                  decoration: BoxDecoration(
                    color: on ? sigColor : Colors.white12,
                    borderRadius: BorderRadius.circular(2),
                  ),
                );
              }),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(snap.operatorName,
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13),
                      overflow: TextOverflow.ellipsis),
                  Text(
                    '${snap.networkType}${snap.selectedTower != null ? ' • ${snap.selectedTower!.bandLabel}' : ''}',
                    style: const TextStyle(color: CyberColors.cyan, fontSize: 11, fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            CyberBadge(
              label: dbm != null ? '$dbm dBm' : (snap.primaryLevel != null ? 'LVL ${snap.primaryLevel}/4' : 'NO CELL'),
              color: sigColor,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPermissionBanner() {
    final msg = _gpsServiceDisabled
        ? 'Turn on GPS / Location Services to locate nearby cell towers on the map.'
        : 'Allow Location & Phone permissions so Android can report your real cell tower IDs and signal strength.';
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 2),
      child: CyberCard(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        radius: 14,
        borderColor: CyberColors.amber.withValues(alpha: 0.35),
        backgroundColor: CyberColors.amber.withValues(alpha: 0.08),
        child: Row(
          children: [
            const Icon(CupertinoIcons.exclamationmark_triangle_fill, color: CyberColors.amber, size: 17),
            const SizedBox(width: 8),
            Expanded(child: Text(msg, style: const TextStyle(color: Colors.white70, fontSize: 11))),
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
              child: Text(_gpsServiceDisabled ? 'Enable' : 'Allow',
                  style: const TextStyle(color: CyberColors.amber, fontWeight: FontWeight.bold, fontSize: 12)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSegmentedTabs() {
    final items = [
      ('Map', CupertinoIcons.map_fill),
      ('Signal', CupertinoIcons.waveform_path_ecg),
      ('Compass', CupertinoIcons.compass_fill),
      ('Towers', CupertinoIcons.antenna_radiowaves_left_right),
    ];

    return Container(
      margin: const EdgeInsets.fromLTRB(20, 6, 20, 6),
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
              onTap: () => _setTab(i),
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
  // TAB 0: 60FPS SMOOTH INTERACTIVE MAP
  // =========================================================================

  Widget _buildMapTab() {
    final center = _userLocation ?? _trilateratedCenter ?? const lat_lng.LatLng(6.9271, 79.8612);
    final snap = _rf.value;
    final mappedTowers = snap.cells.where((c) => c.hasCoordinates).toList();
    final active = snap.selectedTower ?? snap.cells.where((c) => c.isRegistered).firstOrNull;
    final hasActiveGeo = active != null && active.hasCoordinates && _userLocation != null;

    final rangeRing = active?.estimatedSignalRadiusMeters;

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
            border: Border.all(color: CyberColors.cyan.withValues(alpha: 0.22)),
          ),
          clipBehavior: Clip.antiAlias,
          child: FlutterMap(
            mapController: _mapController,
            options: MapOptions(
              initialCenter: center,
              initialZoom: _userLocation != null ? 14.8 : 11.5,
              minZoom: 4.0,
              maxZoom: 18.5,
              interactionOptions: const InteractionOptions(flags: InteractiveFlag.all),
            ),
            children: [
              TileLayer(
                urlTemplate: tileUrl,
                subdomains: subdomains,
                userAgentPackageName: 'com.warpshield.vpn',
              ),
              if (_userLocation != null && rangeRing != null)
                CircleLayer(
                  circles: [
                    CircleMarker(
                      point: _userLocation!,
                      radius: rangeRing,
                      useRadiusInMeter: true,
                      color: CyberColors.amber.withValues(alpha: 0.05),
                      borderColor: CyberColors.amber.withValues(alpha: 0.48),
                      borderStrokeWidth: 1.5,
                    ),
                  ],
                ),
              if (_trilateratedCenter != null)
                CircleLayer(
                  circles: [
                    CircleMarker(
                      point: _trilateratedCenter!,
                      radius: (_trilateratedAccuracy ?? 350).clamp(100, 1500),
                      useRadiusInMeter: true,
                      color: CyberColors.violet.withValues(alpha: 0.08),
                      borderColor: CyberColors.violet.withValues(alpha: 0.45),
                      borderStrokeWidth: 1.5,
                    ),
                  ],
                ),
              if (mappedTowers.isNotEmpty)
                CircleLayer(
                  circles: mappedTowers.map((t) {
                    final isServing = t.isRegistered || t.cacheKey == active?.cacheKey;
                    final col = isServing ? CyberColors.cyan : CyberColors.violet;
                    return CircleMarker(
                      point: lat_lng.LatLng(t.latitude!, t.longitude!),
                      radius: (t.rangeMeters ?? 380).clamp(140, 2000),
                      useRadiusInMeter: true,
                      color: col.withValues(alpha: 0.11),
                      borderColor: col.withValues(alpha: 0.5),
                      borderStrokeWidth: 1.5,
                    );
                  }).toList(),
                ),
              if (hasActiveGeo)
                PolylineLayer(
                  polylines: [
                    Polyline(
                      points: [_userLocation!, lat_lng.LatLng(active.latitude!, active.longitude!)],
                      strokeWidth: 2.8,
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
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: CyberColors.cyan.withValues(alpha: 0.22),
                              border: Border.all(color: CyberColors.cyan.withValues(alpha: 0.65)),
                            ),
                          ),
                          Container(
                            width: 15,
                            height: 15,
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
                      width: 72,
                      height: 56,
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
                                boxShadow: [BoxShadow(color: col.withValues(alpha: 0.55), blurRadius: 8)],
                              ),
                              child: Icon(CupertinoIcons.antenna_radiowaves_left_right, color: col, size: 15),
                            ),
                            const SizedBox(height: 2),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.85),
                                borderRadius: BorderRadius.circular(5),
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

        // TOP GPS / STATUS CHIP
        Positioned(
          top: 12,
          left: 24,
          right: 24,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              CyberBadge(
                label: _userLocation != null ? 'GPS ±${(_gpsAccuracy ?? 0).toStringAsFixed(0)}m' : 'LOCATING GPS…',
                color: _userLocation != null ? CyberColors.green : CyberColors.amber,
                pulse: _userLocation != null,
              ),
              CyberBadge(
                label: mappedTowers.isNotEmpty
                    ? '${mappedTowers.length} VERIFIED TOWER${mappedTowers.length == 1 ? '' : 'S'}'
                    : (rangeRing != null ? 'SIGNAL RING ~${_formatDistance(rangeRing)}' : 'RADAR READY'),
                color: mappedTowers.isNotEmpty ? CyberColors.cyan : CyberColors.amber,
              ),
            ],
          ),
        ),

        // FLOATING MAP CONTROLS (top-right above bottom card)
        Positioned(
          bottom: 186,
          right: 26,
          child: Column(
            children: [
              _mapFab('layer', CupertinoIcons.layers_fill, () {
                setState(() => _mapTileStyle = (_mapTileStyle + 1) % 3);
              }),
              const SizedBox(height: 8),
              if (hasActiveGeo) ...[
                _mapFab('fit', CupertinoIcons.arrow_up_left_arrow_down_right, () {
                  final bounds = LatLngBounds.fromPoints([
                    _userLocation!,
                    lat_lng.LatLng(active.latitude!, active.longitude!),
                  ]);
                  _mapController.fitCamera(CameraFit.bounds(bounds: bounds, padding: const EdgeInsets.all(75)));
                }),
                const SizedBox(height: 8),
              ],
              _mapFab('zin', Icons.add, () {
                _animatedMapMove(_mapController.camera.center, (_mapController.camera.zoom + 1.2).clamp(4.0, 18.5));
              }),
              const SizedBox(height: 8),
              _mapFab('zout', Icons.remove, () {
                _animatedMapMove(_mapController.camera.center, (_mapController.camera.zoom - 1.2).clamp(4.0, 18.5));
              }),
              const SizedBox(height: 8),
              FloatingActionButton.small(
                heroTag: 'recenter_gps',
                backgroundColor: CyberColors.cyan,
                onPressed: () async {
                  HapticFeedback.lightImpact();
                  if (_userLocation != null) _animatedMapMove(_userLocation!, 15.6);
                  await _determineUserPosition(animateTo: true);
                },
                child: _isLocating
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: Colors.black, strokeWidth: 2))
                    : const Icon(CupertinoIcons.location_fill, color: Colors.black, size: 18),
              ),
            ],
          ),
        ),

        // USER-FRIENDLY BOTTOM TOWER SUMMARY CARD
        Positioned(
          left: 24,
          right: 24,
          bottom: 94,
          child: ValueListenableBuilder<_RfSnapshot>(
            valueListenable: _rf,
            builder: (_, s, _) {
              final cur = s.selectedTower ?? s.cells.where((c) => c.isRegistered).firstOrNull;
              final curHasGeo = cur != null && cur.hasCoordinates && _userLocation != null;
              final d = curHasGeo
                  ? _distanceMeters(_userLocation!.latitude, _userLocation!.longitude, cur.latitude!, cur.longitude!)
                  : null;
              final b = curHasGeo
                  ? _bearingDeg(_userLocation!.latitude, _userLocation!.longitude, cur.latitude!, cur.longitude!)
                  : null;

              return CyberCard(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                radius: 16,
                borderColor: CyberColors.cyan.withValues(alpha: 0.25),
                onTap: cur == null ? null : () => _showTowerSheet(cur),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: (curHasGeo ? CyberColors.cyan : CyberColors.amber).withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(11),
                      ),
                      child: Icon(
                        curHasGeo ? CupertinoIcons.location_north_fill : CupertinoIcons.antenna_radiowaves_left_right,
                        color: curHasGeo ? CyberColors.cyan : CyberColors.amber,
                        size: 18,
                      ),
                    ),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            cur == null
                                ? 'No active SIM cell detected'
                                : (curHasGeo
                                    ? '${cur.displayName} • ${_formatDistance(d!)} ${_cardinal(b!)}'
                                    : '${cur.displayName}${cur.timingAdvanceMeters != null ? ' (~${cur.timingAdvanceMeters!.toStringAsFixed(0)}m TA)' : ''}'),
                            style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w800),
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            cur == null
                                ? 'Showing your live GPS position on map'
                                : (curHasGeo
                                    ? 'Exact tower from ${cur.locationProvider} • Tap for specs'
                                    : _friendlyVerdict(s.primaryDbm)),
                            style: const TextStyle(color: CyberColors.textSecondary, fontSize: 10),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    if (cur != null)
                      const Icon(CupertinoIcons.chevron_right, color: CyberColors.textMuted, size: 15),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _mapFab(String tag, IconData icon, VoidCallback onTap) {
    return FloatingActionButton.small(
      heroTag: tag,
      backgroundColor: CyberColors.surface.withValues(alpha: 0.92),
      onPressed: onTap,
      child: Icon(icon, color: Colors.white, size: 17),
    );
  }

  // =========================================================================
  // TAB 1: TELEMETRY & FRIENDLY QUALITY GUIDE
  // =========================================================================

  Widget _buildTelemetryTab(_RfSnapshot snap) {
    final dbm = snap.primaryDbm;
    final sigColor = _sigColor(dbm);
    final active = snap.selectedTower ?? snap.cells.where((c) => c.isRegistered).firstOrNull;
    final progress = dbm == null ? 0.0 : ((dbm + 125) / 65.0).clamp(0.0, 1.0);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 6, 20, 100),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CyberCard(
            borderColor: sigColor.withValues(alpha: 0.35),
            glow: true,
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('LIVE SIGNAL STRENGTH',
                        style: TextStyle(color: CyberColors.textSecondary, fontSize: 10, fontWeight: FontWeight.w800, letterSpacing: 1.2)),
                    CyberBadge(label: snap.networkType, color: sigColor),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(dbm != null ? '$dbm' : '--',
                        style: TextStyle(color: sigColor, fontSize: 48, fontWeight: FontWeight.w900)),
                    const SizedBox(width: 6),
                    const Text('dBm', style: TextStyle(color: CyberColors.textSecondary, fontSize: 16, fontWeight: FontWeight.w700)),
                  ],
                ),
                const SizedBox(height: 6),
                Text(_friendlyVerdict(dbm),
                    style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600),
                    textAlign: TextAlign.center),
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
              ],
            ),
          ),
          const SizedBox(height: 14),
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
                        Text('SIGNAL STABILITY', style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w800)),
                      ],
                    ),
                    Text('${snap.history.length} samples', style: const TextStyle(color: CyberColors.textMuted, fontSize: 10)),
                  ],
                ),
                const SizedBox(height: 14),
                SizedBox(
                  height: 120,
                  child: snap.history.length < 2
                      ? const Center(child: Text('Collecting live modem samples…', style: TextStyle(color: CyberColors.textMuted, fontSize: 12)))
                      : LineChart(
                          LineChartData(
                            gridData: FlGridData(
                              show: true,
                              drawVerticalLine: false,
                              horizontalInterval: 15,
                              getDrawingHorizontalLine: (_) => FlLine(color: Colors.white.withValues(alpha: 0.05), strokeWidth: 1),
                            ),
                            titlesData: FlTitlesData(
                              leftTitles: AxisTitles(
                                sideTitles: SideTitles(
                                  showTitles: true,
                                  reservedSize: 34,
                                  interval: 20,
                                  getTitlesWidget: (v, _) => Text('${v.toInt()}', style: const TextStyle(color: CyberColors.textMuted, fontSize: 9)),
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
                                spots: snap.history,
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
          const CyberSectionHeader(title: 'Tower & Radio Details'),
          const SizedBox(height: 10),
          GridView.count(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            crossAxisCount: 2,
            crossAxisSpacing: 10,
            mainAxisSpacing: 10,
            childAspectRatio: 1.9,
            children: [
              _metricTile('SIGNAL POWER (RSRP)', active?.rsrp != null ? '${active!.rsrp} dBm' : 'N/A',
                  active?.rsrp != null ? (active!.rsrp! >= -95 ? 'Strong' : 'Fair') : 'Modem dependent', CyberColors.cyan),
              _metricTile('SIGNAL CLARITY (RSRQ)', active?.rsrq != null ? '${active!.rsrq} dB' : 'N/A',
                  active?.rsrq != null ? (active!.rsrq! >= -12 ? 'Low congestion' : 'Busy tower') : 'Modem dependent', CyberColors.green),
              _metricTile('NOISE RATIO (SINR)', active?.sinr != null ? '${active!.sinr} dB' : 'N/A',
                  active?.sinr != null ? (active!.sinr! >= 10 ? 'Fast throughput' : 'Noisy RF') : 'Modem dependent', CyberColors.violet),
              _metricTile('EST. TOWER RANGE', active?.estimatedSignalRadiusMeters != null ? '~${_formatDistance(active!.estimatedSignalRadiusMeters!)}' : 'N/A',
                  active?.timingAdvance != null ? 'From Timing Advance' : 'From Signal Path-Loss', CyberColors.amber),
              _metricTile('CELL ID (CID)', active?.cid != null ? '${active!.cid}' : 'N/A', 'Unique sector ID', Colors.white70),
              _metricTile('AREA CODE (TAC/LAC)', active?.tac != null ? '${active!.tac}' : 'N/A', 'Tracking region', Colors.white70),
            ],
          ),
        ],
      ),
    );
  }

  Widget _metricTile(String title, String val, String hint, Color accent) {
    return CyberCard(
      padding: const EdgeInsets.all(12),
      radius: 14,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(title, style: TextStyle(color: accent, fontSize: 9, fontWeight: FontWeight.w800), overflow: TextOverflow.ellipsis),
          const Spacer(),
          Text(val, style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w800), overflow: TextOverflow.ellipsis),
          Text(hint, style: const TextStyle(color: CyberColors.textMuted, fontSize: 10), overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }

  // =========================================================================
  // TAB 2: LIVE ROTATING AZIMUTH COMPASS
  // =========================================================================

  Widget _buildAzimuthTab(_RfSnapshot snap) {
    final active = snap.selectedTower ?? snap.cells.where((c) => c.isRegistered).firstOrNull;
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
                decoration: BoxDecoration(shape: BoxShape.circle, color: CyberColors.amber.withValues(alpha: 0.14)),
                child: const Icon(CupertinoIcons.compass, color: CyberColors.amber, size: 42),
              ),
              const SizedBox(height: 16),
              Text(
                active == null ? 'No Active Cell Tower' : 'Tower Coordinates Not in Open DB',
                style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w800),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                active == null
                    ? 'Waiting for Android TelephonyManager cell info.'
                    : '${active.displayName} (MCC ${active.mcc ?? '-'}, MNC ${active.mnc ?? '-'}, TAC ${active.tac ?? '-'}) is not yet mapped in BeaconDB / OpenCellDB.',
                style: const TextStyle(color: CyberColors.textSecondary, fontSize: 12, height: 1.5),
                textAlign: TextAlign.center,
              ),
              if (active != null && active.estimatedSignalRadiusMeters != null) ...[
                const SizedBox(height: 14),
                CyberBadge(
                  label: 'ESTIMATED DISTANCE: ~${_formatDistance(active.estimatedSignalRadiusMeters!)}',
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

    return ValueListenableBuilder<double?>(
      valueListenable: _phoneHeading,
      builder: (_, heading, _) {
        final h = heading ?? 0.0;
        final relativeDeg = ((bearing - h) + 540.0) % 360.0 - 180.0;
        final aligned = heading != null && relativeDeg.abs() <= 14.0;
        if (aligned && !_alignedHapticSent) {
          _alignedHapticSent = true;
          HapticFeedback.lightImpact();
        } else if (!aligned) {
          _alignedHapticSent = false;
        }
        final col = aligned ? CyberColors.green : CyberColors.cyan;

        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 100),
          child: Column(
            children: [
              CyberCard(
                borderColor: col.withValues(alpha: 0.35),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(color: col.withValues(alpha: 0.14), shape: BoxShape.circle),
                      child: Icon(CupertinoIcons.compass_fill, color: col, size: 26),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            aligned ? 'FACING CELL TOWER!' : 'TURN PHONE TOWARD ${_cardinal(bearing)}',
                            style: TextStyle(color: col, fontSize: 10, fontWeight: FontWeight.w800, letterSpacing: 1),
                          ),
                          const SizedBox(height: 2),
                          Text('${bearing.toStringAsFixed(0)}° ${_cardinal(bearing)} • ${_formatDistance(distM)}',
                              style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w800)),
                          Text(
                            heading != null ? 'Phone heading: ${heading.toStringAsFixed(0)}°' : 'Static North-up (no compass sensor)',
                            style: const TextStyle(color: CyberColors.textSecondary, fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 26),
              SizedBox(
                width: 256,
                height: 256,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    // Rotating North-referenced compass ring
                    Transform.rotate(
                      angle: -h * (pi / 180.0),
                      child: SizedBox(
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
                                border: Border.all(color: col.withValues(alpha: 0.25), width: 2),
                              ),
                            ),
                            for (final r in [92.0, 162.0])
                              Container(
                                width: r,
                                height: r,
                                decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.white.withValues(alpha: 0.06))),
                              ),
                            const Positioned(top: 8, child: Text('N', style: TextStyle(color: CyberColors.cyan, fontWeight: FontWeight.w900, fontSize: 13))),
                            const Positioned(bottom: 8, child: Text('S', style: TextStyle(color: Colors.white54, fontWeight: FontWeight.bold, fontSize: 12))),
                            const Positioned(left: 10, child: Text('W', style: TextStyle(color: Colors.white54, fontWeight: FontWeight.bold, fontSize: 12))),
                            const Positioned(right: 10, child: Text('E', style: TextStyle(color: Colors.white54, fontWeight: FontWeight.bold, fontSize: 12))),
                          ],
                        ),
                      ),
                    ),
                    // Tower target pointer relative to phone heading
                    Transform.rotate(
                      angle: (bearing - h) * (pi / 180.0),
                      child: Column(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: col,
                              shape: BoxShape.circle,
                              boxShadow: [BoxShadow(color: col.withValues(alpha: 0.75), blurRadius: 14)],
                            ),
                            child: const Icon(CupertinoIcons.antenna_radiowaves_left_right, size: 15, color: Colors.black),
                          ),
                          Container(width: 2.5, height: 86, color: col.withValues(alpha: 0.8)),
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
              const SizedBox(height: 24),
              CyberCard(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    _statCol('DISTANCE', _formatDistance(distM)),
                    _statCol('TOWER', '${bearing.toStringAsFixed(0)}°'),
                    _statCol('PHONE', heading != null ? '${heading.toStringAsFixed(0)}°' : '--'),
                    _statCol('SOURCE', active.locationProvider ?? 'DB'),
                  ],
                ),
              ),
            ],
          ),
        );
      },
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
  // TAB 3: DETECTED TOWERS LIST
  // =========================================================================

  Widget _buildTowersTab(_RfSnapshot snap) {
    if (snap.cells.isEmpty) {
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
                  snap.simOperatorName.isEmpty
                      ? 'No active SIM/cellular cells reported by Android.'
                      : 'SIM (${snap.simOperatorName}) detected; waiting for modem cell info.',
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
      itemCount: snap.cells.length,
      itemBuilder: (context, index) {
        final t = snap.cells[index];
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
                  decoration: BoxDecoration(color: col.withValues(alpha: 0.16), shape: BoxShape.circle),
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
                      const SizedBox(height: 3),
                      Text(
                        '${t.bandLabel}${t.pci != null ? ' • PCI ${t.pci}' : ''}${t.tac != null ? ' • TAC ${t.tac}' : ''}',
                        style: const TextStyle(color: CyberColors.textSecondary, fontSize: 11),
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        dist != null
                            ? '$dist away (${t.locationProvider})'
                            : (t.estimatedSignalRadiusMeters != null
                                ? 'Est. radius ~${_formatDistance(t.estimatedSignalRadiusMeters!)}'
                                : 'Unmapped in Open DB'),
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
                    Text(t.dbm != null ? '${t.dbm} dBm' : '--',
                        style: TextStyle(color: _sigColor(t.dbm), fontWeight: FontWeight.w800, fontSize: 12)),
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
            Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2)))),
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
                IconButton(onPressed: () => Navigator.pop(ctx), icon: const Icon(CupertinoIcons.xmark_circle_fill, color: Colors.white38)),
              ],
            ),
            const SizedBox(height: 14),
            CyberCard(
              padding: const EdgeInsets.all(14),
              radius: 16,
              child: Column(
                children: [
                  _sheetRow('Carrier / PLMN', '${_rf.value.operatorName} (${t.mcc ?? '-'}-${t.mnc ?? '-'})'),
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
                  if (t.estimatedSignalRadiusMeters != null) ...[
                    const Divider(color: Colors.white10),
                    _sheetRow('Est. Signal Range', '~${_formatDistance(t.estimatedSignalRadiusMeters!)}'),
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
                        final cur = _rf.value;
                        _rf.value = _RfSnapshot(
                          operatorName: cur.operatorName,
                          simOperatorName: cur.simOperatorName,
                          networkType: cur.networkType,
                          countryIso: cur.countryIso,
                          mccMnc: cur.mccMnc,
                          primaryDbm: cur.primaryDbm,
                          primaryLevel: cur.primaryLevel,
                          cells: cur.cells,
                          selectedTower: t,
                          history: cur.history,
                        );
                        Navigator.pop(ctx);
                        _setTab(0);
                        Future.delayed(const Duration(milliseconds: 120), () {
                          _animatedMapMove(lat_lng.LatLng(t.latitude!, t.longitude!), 15.8);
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
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: const BorderSide(color: Colors.white12)),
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
                    labelStyle: TextStyle(color: sel ? Colors.black : Colors.white70, fontSize: 11, fontWeight: FontWeight.bold),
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
        children: const [
          SizedBox(width: 56, height: 56, child: CircularProgressIndicator(color: CyberColors.cyan, strokeWidth: 3)),
          SizedBox(height: 18),
          Text('Reading Cellular Modem & GPS…', style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700)),
          SizedBox(height: 6),
          Text('Scanning serving cells and tower coordinates', style: TextStyle(color: CyberColors.textSecondary, fontSize: 12)),
        ],
      ).animate().fadeIn(),
    );
  }
}
