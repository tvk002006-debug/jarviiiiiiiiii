import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:figgy_app/services/api_service.dart';
import 'package:figgy_app/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Chennai hub zones — aligned with Flask `ZONE_COORDS` / `GET /api/weather/zone/<zone>`.
const List<String> _kApiZones = ['North', 'South', 'East', 'West', 'Central'];

const Map<String, String> _kZonePlaceNames = {
  'North': 'Perambur',
  'South': 'Tambaram',
  'East': 'Adyar',
  'West': 'Porur',
  'Central': 'T Nagar',
};

/// Maps API zone → compass slot letter (fixed layout in [_buildZoneCompassChart]).
const Map<String, String> _kCompassSlot = {
  'North': 'D',
  'West': 'B',
  'East': 'E',
  'South': 'A',
  'Central': 'C',
};

enum _ZoneBand { avoid, caution, safe, best }

class RadarScreen extends StatefulWidget {
  const RadarScreen({super.key});

  @override
  State<RadarScreen> createState() => _RadarScreenState();
}

class _RadarScreenState extends State<RadarScreen> {
  final ApiService _api = ApiService();

  String _policyStatus = 'active';
  int _selectedTab = 0;

  bool _loading = true;
  String? _loadError;
  String _apiWorkerZone = 'Central';

  Map<String, Map<String, dynamic>> _weatherByZone = {};
  Map<String, Map<String, dynamic>> _demandByZone = {};

  @override
  void initState() {
    super.initState();
    _initData();
  }

  String _normalizeApiZone(String? raw) {
    if (raw == null || raw.trim().isEmpty) return 'Central';
    final t = raw.trim();
    final z = t.length == 1 ? t.toUpperCase() : '${t[0].toUpperCase()}${t.substring(1).toLowerCase()}';
    if (_kApiZones.contains(z)) return z;
    return 'Central';
  }

  Future<void> _initData() async {
    final prefs = await SharedPreferences.getInstance();
    final zone = _normalizeApiZone(prefs.getString('zone'));
    if (!mounted) return;
    setState(() {
      _apiWorkerZone = zone;
      _policyStatus = prefs.getString('policy_status') ?? 'active';
    });
    await _refreshRadar();
  }

  Future<void> _refreshRadar() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final weatherList = await Future.wait(_kApiZones.map(_api.getZoneWeather));
      final demandList = await Future.wait(_kApiZones.map(_api.getZoneDemand));

      final wMap = <String, Map<String, dynamic>>{};
      final dMap = <String, Map<String, dynamic>>{};
      for (var i = 0; i < _kApiZones.length; i++) {
        wMap[_kApiZones[i]] = weatherList[i];
        dMap[_kApiZones[i]] = demandList[i];
      }
      if (!mounted) return;
      setState(() {
        _weatherByZone = wMap;
        _demandByZone = dMap;
        _loading = false;
        _loadError = null;
      });
    } catch (e, st) {
      debugPrint('[RadarScreen] refresh failed: $e\n$st');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = 'Could not load live radar. Check connection and backend.';
      });
    }
  }

  Map<String, dynamic>? get _workerWeather => _weatherByZone[_apiWorkerZone];

  Map<String, dynamic>? get _workerDemand => _demandByZone[_apiWorkerZone];

  _ZoneBand _bandFor(String zone) {
    final w = _weatherByZone[zone];
    final d = _demandByZone[zone];
    if (w == null) return _ZoneBand.caution;
    if (w['disruption_triggered'] == true) return _ZoneBand.avoid;
    final rain = (w['rain_mm_hr'] as num?)?.toDouble() ?? 0;
    if (rain > 25) return _ZoneBand.caution;
    final rec = d?['recommended'] == true;
    final idx = (d?['demand_index'] as num?)?.toDouble() ?? 0;
    if (rec && idx >= 0.65 && rain < 15) return _ZoneBand.best;
    if (rain > 12) return _ZoneBand.caution;
    return _ZoneBand.safe;
  }

  int _bandRank(_ZoneBand b) {
    switch (b) {
      case _ZoneBand.best:
        return 0;
      case _ZoneBand.safe:
        return 1;
      case _ZoneBand.caution:
        return 2;
      case _ZoneBand.avoid:
        return 3;
    }
  }

  Color _colorForBand(_ZoneBand b) {
    switch (b) {
      case _ZoneBand.avoid:
        return Colors.red;
      case _ZoneBand.caution:
        return Colors.orange;
      case _ZoneBand.safe:
        return Colors.green;
      case _ZoneBand.best:
        return AppColors.brandPrimary;
    }
  }

  String _statusLabel(_ZoneBand b) {
    switch (b) {
      case _ZoneBand.avoid:
        return 'Avoid';
      case _ZoneBand.caution:
        return 'Caution';
      case _ZoneBand.safe:
        return 'Safe';
      case _ZoneBand.best:
        return 'Best now';
    }
  }

  String? _bestZoneId() {
    final candidates = _kApiZones.where((z) => _bandFor(z) != _ZoneBand.avoid).toList();
    if (candidates.isEmpty) return null;
    candidates.sort((a, b) {
      final da = (_demandByZone[a]?['demand_index'] as num?)?.toDouble() ?? 0;
      final db = (_demandByZone[b]?['demand_index'] as num?)?.toDouble() ?? 0;
      if (db != da) return db.compareTo(da);
      final ra = (_weatherByZone[a]?['rain_mm_hr'] as num?)?.toDouble() ?? 0;
      final rb = (_weatherByZone[b]?['rain_mm_hr'] as num?)?.toDouble() ?? 0;
      return ra.compareTo(rb);
    });
    return candidates.first;
  }

  List<String> _zonesSortedForList() {
    final zones = List<String>.from(_kApiZones);
    zones.sort((a, b) {
      final cmp = _bandRank(_bandFor(a)).compareTo(_bandRank(_bandFor(b)));
      if (cmp != 0) return cmp;
      final da = (_demandByZone[a]?['demand_index'] as num?)?.toDouble() ?? 0;
      final db = (_demandByZone[b]?['demand_index'] as num?)?.toDouble() ?? 0;
      return db.compareTo(da);
    });
    return zones;
  }

  String _workerRiskBadge() {
    final w = _workerWeather;
    if (w == null) return '—';
    if (w['disruption_triggered'] == true) return 'High';
    final rain = (w['rain_mm_hr'] as num?)?.toDouble() ?? 0;
    final aqi = (w['aqi'] as num?)?.toInt() ?? 0;
    if (rain > 15 || aqi > 200) return 'Moderate';
    return 'Low';
  }

  String _riskBannerTitle() {
    if (_loading && _workerWeather == null) return 'Scanning your city…';
    final w = _workerWeather;
    if (w == null) return 'Radar offline';
    if (_selectedTab == 1) return 'Next few hours';
    if (_selectedTab == 2) return 'All alerts';
    if (w['disruption_triggered'] == true) return 'Disruption detected';
    final rain = (w['rain_mm_hr'] as num?)?.toDouble() ?? 0;
    if (rain > 12) return 'Be careful out there';
    return 'Looking manageable';
  }

  String _riskBannerSubtitle() {
    if (_loading && _workerWeather == null) {
      return 'Pull down to refresh live weather, demand, and parametric triggers.';
    }
    if (_workerWeather == null) {
      return _loadError ?? 'Enable the Figgy backend to see live disruption signals.';
    }
    if (_selectedTab == 1) return _insightNextHours();
    if (_selectedTab == 2) return _insightAllAlerts();
    return _insightRightNow();
  }

  String _insightRightNow() {
    final w = _workerWeather!;
    final place = _kZonePlaceNames[_apiWorkerZone] ?? _apiWorkerZone;
    final rain = (w['rain_mm_hr'] as num?)?.toDouble() ?? 0;
    final label = w['disruption_label'] as String?;
    if (w['disruption_triggered'] == true && label != null) {
      return '$label near $place (${rain.toStringAsFixed(1)} mm/hr). Compare hubs below — greener is safer.';
    }
    if (rain > 12) {
      return 'Rain signal in $place (${rain.toStringAsFixed(1)} mm/hr). Head toward a greener hub if you can move.';
    }
    final best = _bestZoneId();
    final bestName = best != null ? (_kZonePlaceNames[best] ?? best) : 'nearby hubs';
    return 'Conditions in $place look workable. $bestName is strongest on demand right now.';
  }

  String _insightNextHours() {
    final d = _workerDemand;
    if (d == null) return 'Demand forecast loads with your zone signal.';
    final peaks = d['peak_hours'];
    final label = d['forecast_label']?.toString() ?? 'Moderate';
    final idx = (((d['demand_index'] as num?)?.toDouble() ?? 0) * 100).round();
    final peakStr = peaks is List ? peaks.join(', ') : '—';
    return '$label in your hub — demand index ~$idx%. Typical peak IST hours: $peakStr.';
  }

  String _insightAllAlerts() {
    final lines = <String>[];
    for (final z in _kApiZones) {
      final w = _weatherByZone[z];
      final triggers = w?['active_triggers'] as List<dynamic>?;
      if (triggers == null || triggers.isEmpty) continue;
      final place = _kZonePlaceNames[z] ?? z;
      for (final t in triggers) {
        lines.add('$place · ${_triggerLabel(t.toString())}');
      }
    }
    if (lines.isEmpty) {
      return 'No threshold alerts right now. Parametric triggers are clear across Chennai hubs.';
    }
    return lines.join('\n');
  }

  String _triggerLabel(String type) {
    switch (type) {
      case 'RAIN':
        return 'Heavy rain';
      case 'AQI':
        return 'Poor air quality';
      case 'CURFEW':
        return 'Curfew';
      case 'HEAT':
        return 'Extreme heat';
      case 'FLOOD':
        return 'Flood risk';
      default:
        return type;
    }
  }

  List<String> _badgesForZone(String zone) {
    final w = _weatherByZone[zone];
    final d = _demandByZone[zone];
    if (w == null) return ['Live signal pending'];
    final rain = (w['rain_mm_hr'] as num?)?.toDouble() ?? 0;
    final aqi = (w['aqi'] as num?)?.toInt() ?? 0;
    final out = <String>[
      '${rain.toStringAsFixed(1)} mm/hr rain',
      'AQI $aqi',
    ];
    if (d != null) {
      final di = ((d['demand_index'] as num?)?.toDouble() ?? 0);
      out.add(d['forecast_label']?.toString() ?? 'Demand');
      out.add('Index ${(di * 100).round()}%');
    }
    if (w['disruption_triggered'] == true) {
      out.add('Trigger active');
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: AppColors.brandPrimary,
        elevation: 0,
        toolbarHeight: 80,
        scrolledUnderElevation: 0,
        automaticallyImplyLeading: false,
        title: Row(
          children: [
            const Text(
              'figgy',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w900,
                fontSize: 24,
              ),
            ),
            const Expanded(
              child: Center(
                child: Text(
                  'Radar',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                    fontSize: 20,
                  ),
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.2),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.notifications_none_rounded, color: Colors.white, size: 24),
            ),
          ],
        ),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.zero,
        ),
      ),
      body: RefreshIndicator(
        color: AppColors.brandPrimary,
        onRefresh: _refreshRadar,
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
            if (_loadError != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEF2F2),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFFFECACA)),
                  ),
                  child: Text(
                    _loadError!,
                    style: AppTypography.bodySmall.copyWith(color: const Color(0xFF991B1B)),
                  ),
                ),
              ),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20.0),
              child: _buildTopTabs(),
            ),
            const SizedBox(height: 24),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20.0),
              child: _buildRiskBanner(),
            ),
            const SizedBox(height: 32),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20.0),
              child: Text('ZONE COMPASS', style: AppTypography.small.copyWith(color: AppColors.textSecondary, fontWeight: FontWeight.w700, letterSpacing: 1.0)),
            ),
            const SizedBox(height: 16),
            _buildZoneCompassChart(),
            const SizedBox(height: 32),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20.0),
              child: Text('ZONES — TAP TO GO', style: AppTypography.small.copyWith(color: AppColors.textSecondary, fontWeight: FontWeight.w700, letterSpacing: 1.0)),
            ),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20.0),
              child: _buildZoneList(),
            ),
            const SizedBox(height: 32),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20.0),
              child: Text('YOUR EARNINGS TODAY', style: AppTypography.small.copyWith(color: AppColors.textSecondary, fontWeight: FontWeight.w700, letterSpacing: 1.0)),
            ),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20.0),
              child: _buildEarningsRow(),
            ),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20.0),
              child: _buildClaimStatusBanner(),
            ),
            const SizedBox(height: 100),
          ],
        ),
        ),
      ),
    );
  }

  Widget _buildTopTabs() {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: const Color(0xFFF3F4F6),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          _buildTabItem(0, 'Right now'),
          const SizedBox(width: 4),
          _buildTabItem(1, 'Next 4 hrs'),
          const SizedBox(width: 4),
          _buildTabItem(2, 'All alerts'),
        ],
      ),
    );
  }

  Widget _buildTabItem(int index, String label) {
    bool isSelected = _selectedTab == index;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _selectedTab = index),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: isSelected ? Colors.white : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            boxShadow: isSelected ? [BoxShadow(color: Colors.black.withOpacity(0.05), blurRadius: 4, offset: const Offset(0, 2))] : null,
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: AppTypography.bodySmall.copyWith(
              color: isSelected ? AppColors.brandPrimary : AppColors.textSecondary,
              fontWeight: isSelected ? FontWeight.w800 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRiskBanner() {
    final badge = _selectedTab == 0 ? _workerRiskBadge() : '—';
    final badgeColor = badge == 'High'
        ? const Color(0xFF991B1B)
        : (badge == 'Moderate' ? const Color(0xFF9A3412) : const Color(0xFF15803D));
    final badgeBg = badge == 'High'
        ? const Color(0xFFFEE2E2)
        : (badge == 'Moderate' ? const Color(0xFFFFEDD5) : const Color(0xFFD1FAE5));

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7ED),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFFED7AA)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  _riskBannerTitle(),
                  style: AppTypography.h3.copyWith(fontWeight: FontWeight.w800, color: const Color(0xFF9A3412)),
                ),
              ),
              if (_selectedTab == 0)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: badgeBg,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    badge,
                    style: AppTypography.small.copyWith(color: badgeColor, fontWeight: FontWeight.w800),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            _riskBannerSubtitle(),
            style: AppTypography.bodyMedium.copyWith(color: const Color(0xFF9A3412), height: 1.5, fontWeight: FontWeight.w400),
          ),
        ],
      ),
    );
  }

  Offset _hubOffsetForZone(
    String zone,
    double cx,
    double cy,
    double rSafe,
    double rCaution,
  ) {
    switch (zone) {
      case 'North':
        return Offset(cx + math.cos(-math.pi * 0.5) * rCaution * 0.9, cy + math.sin(-math.pi * 0.5) * rCaution * 0.9);
      case 'West':
        return Offset(cx + math.cos(math.pi * 0.9) * rCaution * 0.78, cy + math.sin(math.pi * 0.9) * rCaution * 0.78);
      case 'East':
        return Offset(cx + math.cos(-math.pi * 0.08) * rCaution * 0.85, cy + math.sin(-math.pi * 0.08) * rCaution * 0.85);
      case 'South':
        return Offset(cx + math.cos(math.pi * 0.65) * rSafe * 1.5, cy + math.sin(math.pi * 0.65) * rSafe * 1.5);
      case 'Central':
      default:
        return Offset(cx + math.cos(math.pi * 0.28) * rSafe * 1.5, cy + math.sin(math.pi * 0.28) * rSafe * 1.5);
    }
  }

  Widget _buildCompassZoneDot(String apiZone, Offset pos) {
    final band = _bandFor(apiZone);
    final color = _colorForBand(band);
    final slot = _kCompassSlot[apiZone] ?? '?';
    final short = _kZonePlaceNames[apiZone] ?? apiZone;
    final bestId = _bestZoneId();
    final showBestBadge = bestId == apiZone && band == _ZoneBand.best;

    Widget dotRow() {
      final showCheck = band == _ZoneBand.safe || band == _ZoneBand.best;
      if (showCheck) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 2),
            Icon(Icons.check_circle_rounded, color: color, size: 12),
          ],
        );
      }
      return Container(
        width: 11,
        height: 11,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      );
    }

    final plainLabel = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        dotRow(),
        const SizedBox(height: 3),
        Text(
          'Zone $slot',
          style: TextStyle(
            color: band == _ZoneBand.avoid ? const Color(0xFF7F1D1D) : const Color(0xFF1C1917),
            fontWeight: FontWeight.w700,
            fontSize: 10,
          ),
        ),
        Text(
          short,
          style: const TextStyle(color: Color(0xFF57534E), fontWeight: FontWeight.w600, fontSize: 8, height: 1.1),
        ),
      ],
    );

    if (showBestBadge) {
      return Positioned(
        left: pos.dx - 30,
        top: pos.dy - 20,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            dotRow(),
            const SizedBox(height: 3),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFFFBD38D), width: 1.5),
                boxShadow: const [BoxShadow(color: Colors.black12, blurRadius: 4)],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Zone $slot', style: const TextStyle(color: Colors.black, fontWeight: FontWeight.w900, fontSize: 10, height: 1.2)),
                  const Text('Best now', style: TextStyle(color: Color(0xFF9A3412), fontWeight: FontWeight.w600, fontSize: 8, height: 1.2)),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Positioned(
      left: pos.dx - 24,
      top: pos.dy - 22,
      child: plainLabel,
    );
  }

  Widget _buildZoneCompassChart() {
    // Fixed chart diameter — keeps it compact regardless of screen width
    const double chartDiameter = 280.0;
    const double cx = chartDiameter / 2;
    const double cy = chartDiameter / 2;

    // Ring radii (proportional to fixed chart size)
    const rInner = chartDiameter * 0.10;
    const rSafe = chartDiameter * 0.22;
    const rCaution = chartDiameter * 0.38;
    const rAvoid = chartDiameter * 0.50;

    final dD = _hubOffsetForZone('North', cx, cy, rSafe, rCaution);
    final dB = _hubOffsetForZone('West', cx, cy, rSafe, rCaution);
    final dE = _hubOffsetForZone('East', cx, cy, rSafe, rCaution);
    final dA = _hubOffsetForZone('South', cx, cy, rSafe, rCaution);
    final dC = _hubOffsetForZone('Central', cx, cy, rSafe, rCaution);

    final rec = _bestZoneId() ?? 'Central';
    final recOffset = _hubOffsetForZone(rec, cx, cy, rSafe, rCaution);
    final youLabel = _kZonePlaceNames[_apiWorkerZone] ?? _apiWorkerZone;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(horizontal: 20),
      padding: const EdgeInsets.symmetric(vertical: 16),
      decoration: BoxDecoration(
        color: const Color(0xFFF9F5F2),
        borderRadius: BorderRadius.circular(24),
      ),
      child: Center(
        child: SizedBox(
          width: chartDiameter,
          height: chartDiameter,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _CompassPainter(
                    rInner: rInner,
                    rSafe: rSafe,
                    rCaution: rCaution,
                    rAvoid: rAvoid,
                    recommendedHubOffset: recOffset,
                    center: const Offset(cx, cy),
                  ),
                ),
              ),
              const Positioned(
                top: 6,
                left: 0,
                right: 0,
                child: Center(
                  child: Text('Avoid', style: TextStyle(color: Color(0xFFEF4444), fontWeight: FontWeight.w700, fontSize: 10)),
                ),
              ),
              Positioned(
                left: 6,
                top: cy - 8,
                child: const Text('Safe', style: TextStyle(color: Color(0xFF22C55E), fontWeight: FontWeight.w700, fontSize: 10)),
              ),
              Positioned(
                right: 6,
                top: cy - 8,
                child: const Text('Caution', style: TextStyle(color: Color(0xFFF59E0B), fontWeight: FontWeight.w700, fontSize: 10)),
              ),
              const Positioned(
                bottom: 6,
                left: 0,
                right: 0,
                child: Center(
                  child: Text('Safe', style: TextStyle(color: Color(0xFF22C55E), fontWeight: FontWeight.w700, fontSize: 10)),
                ),
              ),
              _buildCompassZoneDot('North', dD),
              _buildCompassZoneDot('West', dB),
              _buildCompassZoneDot('East', dE),
              _buildCompassZoneDot('South', dA),
              _buildCompassZoneDot('Central', dC),
              Positioned(
                left: cx - 28,
                top: cy - 28,
                child: Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: const Color(0xFFEA7B4B).withOpacity(0.9),
                    shape: BoxShape.circle,
                    boxShadow: [BoxShadow(color: const Color(0xFFEA7B4B).withOpacity(0.3), blurRadius: 8)],
                  ),
                  alignment: Alignment.center,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('You', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 11, height: 1.1)),
                      Text(
                        youLabel,
                        style: const TextStyle(color: Colors.white70, fontSize: 8, height: 1.1),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }


  Widget _buildZoneList() {
    final zones = _zonesSortedForList();
    final best = _bestZoneId();
    final children = <Widget>[];
    for (var i = 0; i < zones.length; i++) {
      final z = zones[i];
      final band = _bandFor(z);
      final place = _kZonePlaceNames[z] ?? z;
      final slot = _kCompassSlot[z] ?? '?';
      final here = z == _apiWorkerZone;
      final isRec = best == z && band == _ZoneBand.best;
      final isAlt = band == _ZoneBand.safe && best != null && z != best;
      final w = _weatherByZone[z];
      final dis = w?['disruption_triggered'] == true;
      if (i > 0) children.add(const SizedBox(height: 16));
      children.add(
        _buildZoneCard(
          zone: '$place hub',
          zoneKey: slot,
          distance: here ? '0 km' : '—',
          time: here ? 'you are here' : 'live signal',
          status: _statusLabel(band),
          statusColor: _colorForBand(band),
          badges: _badgesForZone(z),
          isRecommended: isRec,
          isAlternative: isAlt,
          child: (here && dis && _policyStatus == 'active')
              ? _buildZoneActionRow('Protection auto-on', 'View shield')
              : null,
        ),
      );
    }
    return Column(children: children);
  }

  Widget _buildZoneCard({
    required String zone,
    required String zoneKey,
    required String distance,
    required String time,
    required String status,
    required Color statusColor,
    required List<String> badges,
    bool isRecommended = false,
    bool isAlternative = false,
    Widget? child,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: isRecommended ? AppColors.brandPrimary : AppColors.border, width: isRecommended ? 1.5 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          if (isRecommended)
            Positioned(
              left: 0, top: 0, bottom: 0,
              child: Container(width: 4, color: AppColors.brandPrimary),
            ),
          Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: statusColor.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Center(
                        child: Text(zoneKey, style: AppTypography.h3.copyWith(color: statusColor)),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(zone, style: AppTypography.bodyLarge.copyWith(fontWeight: FontWeight.w800, color: Colors.black)),
                          Text('$distance • $time', style: AppTypography.bodySmall),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: statusColor.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(status, style: AppTypography.small.copyWith(color: statusColor, fontWeight: FontWeight.w800, fontSize: 11)),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: badges.map((b) => _buildBadge(b)).toList(),
                ),
                if (child != null) ...[
                  const SizedBox(height: 16),
                  const Divider(height: 1, color: Color(0xFFF3F4F6)),
                  const SizedBox(height: 16),
                  child,
                ] else if (isRecommended) ...[
                  const SizedBox(height: 16),
                  const Divider(height: 1, color: Color(0xFFF3F4F6)),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('Recommended for you', style: AppTypography.small),
                      _buildActionChip('Head here →'),
                    ],
                  ),
                ] else if (isAlternative) ...[
                  const SizedBox(height: 16),
                  const Divider(height: 1, color: Color(0xFFF3F4F6)),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('Good alternative', style: AppTypography.small),
                      _buildActionChip('Go here'),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBadge(String label) {
    bool isBoost = label.contains('₹');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: isBoost ? const Color(0xFFECFDF5) : const Color(0xFFF3F4F6),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: isBoost ? const Color(0xFF10B981).withOpacity(0.5) : Colors.transparent),
      ),
      child: Text(
        label,
        style: AppTypography.small.copyWith(
          color: isBoost ? const Color(0xFF059669) : AppColors.textSecondary,
          fontWeight: FontWeight.w600,
          fontSize: 11,
        ),
      ),
    );
  }

  Widget _buildActionChip(String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      child: Text(label, style: AppTypography.bodySmall.copyWith(color: Colors.black, fontWeight: FontWeight.w800)),
    );
  }

  Widget _buildZoneActionRow(String label, String action) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: AppTypography.small),
        _buildActionChip(action),
      ],
    );
  }

  Widget _buildEarningsRow() {
    return Row(
      children: [
        Expanded(
          child: _buildEarningCard('Earned so far', '₹300', '3 rides done'),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: _buildEarningCard('With protection', '₹498', '+₹198 claim', isHighlight: true),
        ),
      ],
    );
  }

  Widget _buildEarningCard(String label, String value, String sub, {bool isHighlight = false}) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFFF9FAFB),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: AppTypography.small),
          const SizedBox(height: 4),
          Text(value, style: AppTypography.h1.copyWith(fontSize: 24, fontWeight: FontWeight.w900)),
          Text(sub, style: AppTypography.small.copyWith(color: isHighlight ? AppColors.brandPrimary : AppColors.textSecondary, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }

  Widget _buildClaimStatusBanner() {
    final w = _workerWeather;
    final dis = w != null && w['disruption_triggered'] == true;
    final label = w?['disruption_label'] as String?;
    final sub = dis && label != null
        ? '$label — check Claims for parametric payout status.'
        : 'Protection watches rain, AQI, heat, and curfew signals for your hub.';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7ED),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFFED7AA).withOpacity(0.5)),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFFED7AA)),
            ),
            child: Icon(
              Icons.verified_user_outlined,
              color: dis ? AppColors.brandPrimary : Colors.orange,
              size: 24,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  dis ? 'Smart Plan · disruption signal' : 'Smart Plan · GigShield active',
                  style: AppTypography.bodySmall.copyWith(fontWeight: FontWeight.w800, color: Colors.black),
                ),
                Text(sub, style: AppTypography.bodySmall.copyWith(fontSize: 12)),
              ],
            ),
          ),
        ],
      ),
    );
  }


}

class _CompassPainter extends CustomPainter {
  final double rInner;
  final double rSafe;
  final double rCaution;
  final double rAvoid;
  final Offset recommendedHubOffset;
  final Offset center;

  const _CompassPainter({
    required this.rInner,
    required this.rSafe,
    required this.rCaution,
    required this.rAvoid,
    required this.recommendedHubOffset,
    required this.center,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // ── Filled zones (outermost to innermost) ─────────────────────────────
    // Avoid zone — light red
    canvas.drawCircle(center, rAvoid, Paint()
      ..color = const Color(0xFFFEE2E2)
      ..style = PaintingStyle.fill);

    // Ring outline for avoid
    canvas.drawCircle(center, rAvoid, Paint()
      ..color = const Color(0xFFFCA5A5)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1);

    // Caution zone — light amber
    canvas.drawCircle(center, rCaution, Paint()
      ..color = const Color(0xFFFEF3C7)
      ..style = PaintingStyle.fill);

    canvas.drawCircle(center, rCaution, Paint()
      ..color = const Color(0xFFFCD34D)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1);

    // Safe zone — light green
    canvas.drawCircle(center, rSafe, Paint()
      ..color = const Color(0xFFDCFCE7)
      ..style = PaintingStyle.fill);

    canvas.drawCircle(center, rSafe, Paint()
      ..color = const Color(0xFF86EFAC)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1);

    // Inner (You) zone — salmon/coral
    canvas.drawCircle(center, rInner + 4, Paint()
      ..color = const Color(0xFFEA7B4B).withOpacity(0.15)
      ..style = PaintingStyle.fill);

    // ── Dashed line from center to recommended hub ───────────────────────
    final dashPaint = Paint()
      ..color = const Color(0xFFF97316).withOpacity(0.6)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;

    final dx = recommendedHubOffset.dx - center.dx;
    final dy = recommendedHubOffset.dy - center.dy;
    final len = math.sqrt(dx * dx + dy * dy);
    const dashLen = 5.0;
    const gapLen = 4.0;
    double drawn = rInner + 6;
    while (drawn < len - 10) {
      final t0 = drawn / len;
      final t1 = math.min((drawn + dashLen) / len, 1.0);
      canvas.drawLine(
        Offset(center.dx + dx * t0, center.dy + dy * t0),
        Offset(center.dx + dx * t1, center.dy + dy * t1),
        dashPaint,
      );
      drawn += dashLen + gapLen;
    }
  }

  @override
  bool shouldRepaint(covariant _CompassPainter old) =>
      old.rInner != rInner ||
      old.rCaution != rCaution ||
      old.recommendedHubOffset != recommendedHubOffset;
}
