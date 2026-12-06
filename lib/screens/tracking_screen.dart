// ignore_for_file: use_build_context_synchronously, deprecated_member_use, curly_braces_in_flow_control_structures, prefer_const_declarations

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/services.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:turf/turf.dart' as turf;

import '../models/property_model.dart';
import '../models/session_model.dart';
import '../services/map_service.dart';
import '../services/network_status_service.dart';
import '../services/offline_session_service.dart';
import '../services/storage_service.dart';
import '../services/supabase_service.dart';
import '../utils/coverage_area.dart';
import '../utils/coverage_geometry.dart';
import '../utils/map_tile_defaults.dart';
import '../utils/session_stats.dart';
import '../widgets/app_ui.dart';
import 'export_screen.dart';
import 'job_summary_screen.dart';

/// Why the GPS stream can't run: location turned off or permission missing.
enum _LocationIssue { servicesOff, permissionDenied, permissionBlocked }

class TrackingScreen extends StatefulWidget {
  final String propertyId;
  final String sessionId;
  final String propertyName;
  final double? tankCapacityGallons;
  final double? applicationRatePerAcre;
  final String? applicationRateUnit;
  final double? chemicalCostPerUnit;
  final double overlapThreshold;
  final bool outdoorMode;

  const TrackingScreen({
    Key? key,
    required this.propertyId,
    required this.sessionId,
    required this.propertyName,
    this.tankCapacityGallons,
    this.applicationRatePerAcre,
    this.applicationRateUnit,
    this.chemicalCostPerUnit,
    this.overlapThreshold = 25,
    this.outdoorMode = false,
  }) : super(key: key);

  @override
  State<TrackingScreen> createState() => _TrackingScreenState();
}

class _TrackingScreenState extends State<TrackingScreen>
    with WidgetsBindingObserver {
  static const String _satelliteUrlTemplate =
      'https://basemap.nationalmap.gov/arcgis/rest/services/USGSImageryOnly/MapServer/tile/{z}/{y}/{x}';

  static const MethodChannel _gnssSupportChannel =
      MethodChannel('spraymap/gnss_support');
  static const EventChannel _rawGnssEventChannel =
      EventChannel('spraymap/raw_gnss_measurements');

  StreamSubscription<Position>? _positionStream;
  StreamSubscription<dynamic>? _rawGnssSubscription;
  StreamSubscription<MagnetometerEvent>? _magnetometerStream;
  Timer? _elapsedTimer;
  Timer? _wakeLockRefreshTimer;
  // Bumped on every (re)start of the GPS stream so a stale start that finishes
  // late can't attach a second listener.
  int _positionStreamGeneration = 0;

  final MapController _mapController = MapController();
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  Property? _property;
  // Signed link to the property's map image (the bucket is private).
  String? _orthomosaicDisplayUrl;
  // Map context saved with a resumed draft, used when the property can't be
  // loaded (offline or removed) and written back into later drafts.
  List<Map<String, dynamic>>? _draftExclusionZones;
  Map<String, dynamic>? _draftOuterBoundary;
  // Also saved with a draft, so a job reopened without a connection keeps
  // its spray zones, the zone being sprayed and the map area.
  List<Map<String, dynamic>>? _draftSpecialZones;
  Map<String, dynamic>? _draftMapGeojson;
  String? _draftZoneSelection;
  LatLngBounds? _mapBounds;
  List<LatLng> _propertyBoundary = [];
  List<Polygon> _exclusionPolygons = [];
  List<List<LatLng>> _exclusionRings = [];
  List<MapEntry<List<LatLng>, String?>> _exclusionRingNotes = const [];
  List<LatLng> _outerBoundaryRing = [];
  List<Polyline> _outerBoundaryDashed = [];
  List<_SpecialZoneOverlay> _specialZones = const [];
  String _activeZoneSelection = _allSprayableSelectionId;

  static const String _allSprayableSelectionId = '__all_sprayable__';
  static const List<double> _presetSwathFeet = [
    2.0,
    3.0,
    4.0,
    5.0,
    6.0,
    8.0,
    10.0
  ];
  static const String _swathPrefPrefix = 'tracking_swath_width_feet';
  static const int _autoPauseInactivitySeconds = 180;
  // Discard GPS fixes worse than 8 m — tighter than the old 16 m threshold to
  // eliminate the 2+ m drift and random long-line artefacts reported in testing.
  static const double _maxAcceptedAccuracyMeters = 8.0;
  // A fresh smoothing window starts after this long without a usable fix.
  static const int _smoothingResetGapSeconds = 5;
  // A recorded point starts a new segment (no distance bridged) after a gap
  // this long or a hop this far from the previous point.
  static const int _segmentGapSeconds = 10;
  // A point is only recorded after moving up to about 12.5 m (GPS noise
  // floor plus the standing-still guard), so a gap needs a clearly bigger
  // hop than that, or slow walking would start a new segment every point
  // and count as zero distance.
  static const double _segmentGapMeters = 25.0;
  static const double _dropoutHopMeters = 13.0;
  // How often the in-progress job is saved on the device.
  static const int _draftSaveIntervalSecondsOnline = 5;
  static const int _draftSaveIntervalSecondsOffline = 2;
  // An online save that takes longer than this falls back to the offline
  // queue.
  static const Duration _onlineSaveTimeout = Duration(seconds: 20);
  // Max distance a point may jump in ≤3 s before being treated as a GPS ghost.
  static const double _maxGpsJumpMeters = 10.0;
  // Rolling-average window used to smooth the recorded path.
  static const int _gpsSmoothingBufferSize = 4;
  static const double _stationarySpeedThresholdMps = 0.85;
  static const double _highPrecisionStationarySpeedThresholdMps = 0.6;
  static const double _stationaryExtraMovementMeters = 4.0;
  static const double _highPrecisionStationaryExtraMovementMeters = 2.2;
  static const double _minAccuracyNoiseFloorMeters = 1.5;
  static const double _maxAccuracyNoiseFloorMeters = 8.5;

  final List<TrackingPath> _paths = [];
  bool _isTracking = true;
  bool _isSessionEnded = false;
  bool _isLoadingMap = true;
  bool _orientationLocked = true;
  bool _outOfBoundsNoticeShown = false;
  DateTime? _lastNoSprayWarning;

  double _swathWidthFeet = 5.0;
  double _latitude = 0;
  double _longitude = 0;
  double _accuracy = 0;
  int _elapsedSeconds = 0;


  bool _isCheckingGnssSupport = true;
  bool _isRawGnssSupported = false;
  bool _highAccuracyGnssEnabled = false;
  final List<String> _rawGnssObsLines = [];
  String? _rawGnssObsContent;
  DateTime _sessionStartedAt = DateTime.now();
  DateTime? _lastMovementAt;
  bool _autoPausedByInactivity = false;
  bool _showOverlapHeatmap = true;
  DateTime? _lastGpsErrorAt;
  final Connectivity _connectivity = Connectivity();
  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  bool _isOfflineMode = false;
  DateTime? _lastOfflineSnapshotAt;
  bool _reachModeEnabled = false;
  bool _isCompassAvailable = false;
  double? _compassHeadingDegrees;
  double _manualHeadingOffsetDegrees = 0;
  double _manualHeadingDegrees = 0;
  final List<_ReachSpraySample> _reachSamples = [];
  bool _cancelDialogOpen = false;
  bool _stopDialogOpen = false;
  // True while a stop / partial save is writing, so Stop can't run twice.
  bool _isSaving = false;
  // Last fix that passed the accuracy gate; drives auto-pause and smoothing.
  DateTime? _lastGoodFixAt;
  // The next recorded point starts a new segment (after a pause, an undo or
  // reopening a saved job), so the hop into it isn't counted as sprayed.
  bool _breakSegmentAtNextPoint = true;
  // True while fixes are too inaccurate to record (shown as a hint).
  bool _gpsWeak = false;
  // Set when location is off or permission is missing; shows a blocking card.
  _LocationIssue? _locationIssue;
  // Raw smoothed compass value; the shown heading only updates on real change.
  double? _smoothedCompassHeading;
  // Completed-job payload last written to the offline queue, kept so notes
  // and photo from the summary can be added to it.
  Map<String, dynamic>? _queuedCompletionPayload;
  _SessionSummary? _sessionSummary;
  // Rolling GPS smoothing buffer — keeps the last N raw positions for averaging.
  final List<LatLng> _gpsSmoothingBuffer = [];
  // Monotonic version counter bumped every time _paths changes.
  // Cached getters compare against this to skip expensive recomputation.
  int _pathVersion = 0;
  int _renderPathVersion = -1;
  List<List<LatLng>> _cachedRenderPath = const [];
  int _distanceVersion = -1;
  double _cachedDistanceMiles = 0;
  int _coverageVersion = -1;
  String _coverageKey = '';
  DateTime _coverageComputedAt = DateTime.fromMillisecondsSinceEpoch(0);
  CoverageEstimate _cachedCoverage = CoverageEstimate.empty;
  int _heatCellsVersion = -1;
  double _cachedSwathForHeat = 0;
  List<_OverlapHeatCell> _cachedHeatCells = const [];
  // Spot treatment mode
  bool _spotTreatmentMode = false;
  double _spotRadiusFeet = 4.0;
  final List<_SpotTreatment> _spotTreatments = [];
  // Points of interest
  final List<_PoiMarker> _poiMarkers = [];
  double? _tankCapacityGallons;
  double? _applicationRatePerAcre;
  String _applicationRateUnit = 'gal';
  double? _chemicalCostPerUnit;
  final Set<int> _triggeredLowProductThresholds = <int>{};
  int? _activeLowProductThreshold;
  // Blackout Mode: dims the entire screen to near-black to save battery and
  // reduce glare during field use. GPS tracking continues normally.
  // On PWAs this is purely cosmetic (the OS still drives the backlight), but
  // combined with "Keep Screen Always On" it minimises OLED power draw and
  // eliminates distracting UI while walking a route.
  bool _blackoutMode = false;
  // Tolerance in degrees for Douglas-Peucker polyline simplification.
  // ~0.000005° ≈ 0.5 m — smooths visual jitter without losing meaningful shape.
  static const double _dpToleranceDeg = 0.000005;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tankCapacityGallons = widget.tankCapacityGallons;
    _applicationRatePerAcre = widget.applicationRatePerAcre;
    _applicationRateUnit = widget.applicationRateUnit ?? 'gal';
    _chemicalCostPerUnit = widget.chemicalCostPerUnit;
    _initializeTracking();
  }

  void _showSnackBar(SnackBar snackBar) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(snackBar);
  }

  /// Returns a smoothed [LatLng] by averaging the last [_gpsSmoothingBufferSize]
  /// raw positions. Eliminates high-frequency jitter without introducing lag.
  LatLng _smoothedGpsPoint(LatLng raw) {
    _gpsSmoothingBuffer.add(raw);
    if (_gpsSmoothingBuffer.length > _gpsSmoothingBufferSize) {
      _gpsSmoothingBuffer.removeAt(0);
    }
    if (_gpsSmoothingBuffer.length == 1) return raw;
    final avgLat = _gpsSmoothingBuffer
            .map((p) => p.latitude)
            .reduce((a, b) => a + b) /
        _gpsSmoothingBuffer.length;
    final avgLng = _gpsSmoothingBuffer
            .map((p) => p.longitude)
            .reduce((a, b) => a + b) /
        _gpsSmoothingBuffer.length;
    return LatLng(avgLat, avgLng);
  }

  // ── Path Smoothing for Rendering ──────────────────────────────────────────
  // Battery-friendly Douglas-Peucker simplification: reduces the number of
  // rendered points so circles and curves look smooth instead of jagged,
  // while keeping the full _paths list untouched for accurate coverage %.

  /// Douglas-Peucker polyline simplification.
  /// [tolerance] is in the same unit as the coordinates (degrees).
  static List<LatLng> _douglasPeucker(List<LatLng> points, double tolerance) {
    if (points.length < 3) return List.of(points);

    // Find the point farthest from the line between first and last.
    double maxDist = 0;
    int index = 0;
    final first = points.first;
    final last = points.last;
    for (int i = 1; i < points.length - 1; i++) {
      final d = _perpendicularDistance(points[i], first, last);
      if (d > maxDist) {
        maxDist = d;
        index = i;
      }
    }

    if (maxDist > tolerance) {
      final left = _douglasPeucker(points.sublist(0, index + 1), tolerance);
      final right = _douglasPeucker(points.sublist(index), tolerance);
      return [...left.sublist(0, left.length - 1), ...right];
    }

    return [first, last];
  }

  /// Perpendicular distance from [point] to the line segment [a]→[b], in degrees.
  static double _perpendicularDistance(LatLng point, LatLng a, LatLng b) {
    final dx = b.longitude - a.longitude;
    final dy = b.latitude - a.latitude;
    if (dx == 0 && dy == 0) {
      // a and b are the same point.
      final ex = point.longitude - a.longitude;
      final ey = point.latitude - a.latitude;
      return math.sqrt(ex * ex + ey * ey);
    }
    final num = (dy * point.longitude -
            dx * point.latitude +
            b.longitude * a.latitude -
            b.latitude * a.longitude)
        .abs();
    final den = math.sqrt(dy * dy + dx * dx);
    return num / den;
  }

  /// Returns a visually smoothed version of the coverage path for map rendering.
  /// Uses Douglas-Peucker to intelligently reduce points so curves and circles
  /// look clean. The full _paths list is kept for accurate coverage % math.
  /// Result is cached and only recomputed when _pathVersion changes.
  List<List<LatLng>> _smoothedRenderPath() {
    if (_pathVersion == _renderPathVersion) return _cachedRenderPath;
    _renderPathVersion = _pathVersion;
    // One line per stretch of driving, so a pause or GPS gap is not drawn
    // as a sprayed straight line.
    final segments = <List<LatLng>>[];
    var current = <LatLng>[];
    for (final p in _paths) {
      if (p.segmentStart && current.isNotEmpty) {
        segments.add(current);
        current = <LatLng>[];
      }
      current.add(LatLng(p.latitude, p.longitude));
    }
    if (current.isNotEmpty) segments.add(current);
    _cachedRenderPath = [
      for (final segment in segments)
        segment.length < 3 ? segment : _douglasPeucker(segment, _dpToleranceDeg),
    ];
    return _cachedRenderPath;
  }

  // ── Spot Treatment ────────────────────────────────────────────────────────

  void _markSpot() {
    if (_latitude == 0 && _longitude == 0) {
      _showSnackBar(AppSnackBar.warning('Waiting for a GPS fix.'));
      return;
    }
    if (widget.outdoorMode) HapticFeedback.mediumImpact();
    setState(() {
      _spotTreatments.add(_SpotTreatment(
        center: LatLng(_latitude, _longitude),
        radiusFeet: _spotRadiusFeet,
        label: 'Spot ${_spotTreatments.length + 1}',
      ));
    });
    _showSnackBar(AppSnackBar.success(
      'Spot ${_spotTreatments.length} marked '
      '(${_spotRadiusFeet.toStringAsFixed(0)} ft radius)',
    ));
  }

  // ── Points of Interest ────────────────────────────────────────────────────

  Future<void> _showPoiPicker() async {
    if (_latitude == 0 && _longitude == 0) {
      _showSnackBar(AppSnackBar.warning('Waiting for a GPS fix.'));
      return;
    }

    const presets = [
      ('ant_hill', 'Ant Hill', Icons.bug_report_outlined),
      ('large_rock', 'Large Rock', Icons.landscape_outlined),
      ('wasp_nest', 'Wasp Nest', Icons.hexagon_outlined),
      ('bare_spot', 'Bare Spot', Icons.circle_outlined),
      ('weed_patch', 'Weed Patch', Icons.grass_outlined),
    ];

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.grey[900],
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              "Note what's here",
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                  ),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                ...presets.map((preset) {
                  final (_, label, icon) = preset;
                  return _PoiPresetChip(
                    label: label,
                    icon: icon,
                    onTap: () {
                      Navigator.pop(ctx);
                      _addPoi(
                          LatLng(_latitude, _longitude), label, icon);
                    },
                  );
                }),
                _PoiPresetChip(
                  label: 'Custom',
                  icon: Icons.add_circle_outline,
                  onTap: () async {
                    Navigator.pop(ctx);
                    final customLabel = await _promptCustomPoiLabel();
                    if (customLabel == null || customLabel.isEmpty) return;
                    _addPoi(LatLng(_latitude, _longitude), customLabel,
                        Icons.place_outlined);
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<String?> _promptCustomPoiLabel() async {
    final ctrl = TextEditingController();
    final result = await showDialog<String?>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('What is here?'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            hintText: 'e.g. Irrigation head, Sprinkler',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Add'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return result;
  }

  void _addPoi(LatLng point, String label, IconData icon) {
    setState(() {
      _poiMarkers.add(_PoiMarker(point: point, label: label, icon: icon));
    });
    _showSnackBar(AppSnackBar.success('Noted on the map: $label'));
  }

  Future<void> _initializeTracking() async {
    // The compass only runs while Reach Mode is on (see _setReachModeEnabled).
    await _initConnectivityMonitoring();
    if (!mounted) return;
    await _loadSwathWidthPreference();
    if (!mounted) return;
    await _checkRawGnssSupport();
    if (!mounted) return;
    await _hydrateFromOfflineDraft();
    if (!mounted) return;
    await _loadPropertyMapData();
    if (!mounted || _isSessionEnded) return;
    // _startTracking checks location access first, then centers on a fresh
    // fix in the background, so there is no separate (blocking) prime here.
    unawaited(_startTracking());
    _startElapsedTimer();
    // Keep screen alive while actively tracking — released on stop/pause/dispose.
    unawaited(_enablePersistentWakelock());
  }

  Future<void> _enablePersistentWakelock() async {
    try {
      await WakelockPlus.enable();
      if (kIsWeb) {
        _wakeLockRefreshTimer?.cancel();
        _wakeLockRefreshTimer = Timer.periodic(
          const Duration(seconds: 20),
          (_) {
            if (_isTracking && !_isSessionEnded) {
              unawaited(WakelockPlus.enable());
            }
          },
        );
      }
    } catch (_) {
      // Keep tracking active even if wake lock can't be acquired.
    }
  }

  Future<void> _disablePersistentWakelock() async {
    _wakeLockRefreshTimer?.cancel();
    _wakeLockRefreshTimer = null;
    try {
      await WakelockPlus.disable();
    } catch (_) {
      // Ignore wake lock cleanup errors.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || _isSessionEnded) return;
    if (_isTracking) {
      unawaited(_enablePersistentWakelock());
    }
    // Coming back from Settings: if GPS was stopped because location was off
    // or not allowed, check again (without re-prompting) and restart it.
    if (_locationIssue != null) {
      unawaited(_startTracking(requestPermission: false));
    }
  }

  Future<void> _hydrateFromOfflineDraft() async {
    try {
      final pending = await OfflineSessionService().getPendingSessions();
      final draft = pending.firstWhere(
        (entry) =>
            entry['id']?.toString() == widget.sessionId &&
            entry['end_time'] == null,
        orElse: () => const <String, dynamic>{},
      );

      if (draft.isEmpty) return;

      final startTimeRaw = draft['start_time']?.toString();
      final parsedStart = startTimeRaw == null
          ? null
          : DateTime.tryParse(startTimeRaw)?.toLocal();

      // Time actually spent tracking, saved with the draft. Older drafts
      // don't have it, so fall back to the span covered by the saved points
      // rather than counting the hours the app was closed.
      final savedElapsed = (draft['elapsed_seconds'] as num?)?.toInt();

      final rawPaths = draft['paths'];
      final hydratedPaths = <TrackingPath>[];
      if (rawPaths is List) {
        for (final entry in rawPaths) {
          if (entry is Map) {
            hydratedPaths.add(
              TrackingPath.fromJson(Map<String, dynamic>.from(entry)),
            );
          }
        }
      }

      // Swath width the job was tracked with; the saved preference (already
      // loaded) stays when an older draft doesn't have it.
      final savedSwath = draft['swath_width_feet'];
      final rawZones = draft['exclusion_zones'];
      final draftZones = rawZones is List
          ? rawZones
              .whereType<Map>()
              .map((zone) => Map<String, dynamic>.from(zone))
              .toList()
          : null;
      final rawBoundary = draft['outer_boundary'];
      final draftBoundary =
          rawBoundary is Map ? Map<String, dynamic>.from(rawBoundary) : null;
      final rawSpecial = draft['special_zones'];
      final draftSpecial = rawSpecial is List
          ? rawSpecial
              .whereType<Map>()
              .map((zone) => Map<String, dynamic>.from(zone))
              .toList()
          : null;
      final rawGeojson = draft['map_geojson'];
      final draftGeojson =
          rawGeojson is Map ? Map<String, dynamic>.from(rawGeojson) : null;
      final draftSelection = draft['active_zone_selection']?.toString();

      if (!mounted) return;
      setState(() {
        if (parsedStart != null) {
          _sessionStartedAt = parsedStart;
        }
        if (savedSwath is num && savedSwath > 0) {
          _swathWidthFeet = _normalizeSwathValue(savedSwath.toDouble());
        }
        _draftExclusionZones = draftZones;
        _draftOuterBoundary = draftBoundary;
        _draftSpecialZones = draftSpecial;
        _draftMapGeojson = draftGeojson;
        _draftZoneSelection = draftSelection;
        if (savedElapsed != null && savedElapsed >= 0) {
          _elapsedSeconds = savedElapsed;
        } else if (parsedStart != null && hydratedPaths.isNotEmpty) {
          _elapsedSeconds = math.max(
            0,
            hydratedPaths.last.timestamp.difference(parsedStart).inSeconds,
          );
        }
        if (hydratedPaths.isNotEmpty) {
          _paths
            ..clear()
            ..addAll(hydratedPaths);
          _pathVersion++;
        }
        // Restart the inactivity clock: the time the app was closed is not
        // "no movement", so a resumed job must not auto-pause straight away.
        _lastMovementAt = DateTime.now();
      });
    } catch (_) {
      // Continue with a fresh in-memory session if draft hydration fails.
    }
  }

  String _swathPrefKey() {
    final userId = context.read<SupabaseService>().currentUserId ?? 'anonymous';
    return '${_swathPrefPrefix}_$userId';
  }

  double _normalizeSwathValue(double value) {
    final clamped = value.clamp(1.0, 10.0);
    return (clamped * 2).round() / 2;
  }

  Future<void> _loadSwathWidthPreference() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getDouble(_swathPrefKey());
      if (saved == null || !mounted) return;

      setState(() {
        _swathWidthFeet = _normalizeSwathValue(saved);
      });
    } catch (_) {
      // Keep default value if preference loading fails.
    }
  }

  Future<void> _persistSwathWidthPreference() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_swathPrefKey(), _swathWidthFeet);
    } catch (_) {
      // Continue if preference persistence fails.
    }
  }

  void _setSwathWidthFeet(double value) {
    final normalized = _normalizeSwathValue(value);
    setState(() {
      _swathWidthFeet = normalized;
    });
    unawaited(_persistSwathWidthPreference());
  }

  bool get _isCustomSwathSelection {
    return !_presetSwathFeet.any((v) => (v - _swathWidthFeet).abs() < 1e-6);
  }

  String get _swathSegmentSelection =>
      _isCustomSwathSelection ? 'custom' : _swathWidthFeet.toStringAsFixed(1);

  Future<void> _openCustomSwathPicker() async {
    var draft = _normalizeSwathValue(_swathWidthFeet);

    final selected = await showDialog<double>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Custom spray width'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${draft.toStringAsFixed(1)} ft',
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 10),
              Slider(
                value: draft,
                min: 1,
                max: 10,
                divisions: 18,
                label: '${draft.toStringAsFixed(1)} ft',
                onChanged: (value) {
                  setDialogState(() {
                    draft = _normalizeSwathValue(value);
                  });
                },
              ),
              const SizedBox(height: 4),
              const Text(
                'Any width from 1 to 10 ft, in half foot steps.',
                style: TextStyle(fontSize: 13),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, draft),
              child: const Text('Use this width'),
            ),
          ],
        ),
      ),
    );

    if (selected == null || !mounted) return;
    _setSwathWidthFeet(selected);
  }

  void _setReachModeEnabled(bool enabled) {
    setState(() => _reachModeEnabled = enabled);
    if (enabled) {
      _startCompassHeadingStream();
    } else {
      _stopCompassHeadingStream();
    }
  }

  void _stopCompassHeadingStream() {
    _magnetometerStream?.cancel();
    _magnetometerStream = null;
  }

  void _startCompassHeadingStream() {
    _magnetometerStream?.cancel();
    _magnetometerStream = magnetometerEventStream().listen(
      (event) {
        final rawHeading =
            (90 - (math.atan2(event.y, event.x) * 180 / math.pi) + 360) % 360;

        if (!mounted) return;
        final previous = _smoothedCompassHeading;
        final smoothed = previous == null
            ? rawHeading
            : _smoothHeading(previous, rawHeading, 0.22);
        _smoothedCompassHeading = smoothed;

        // The sensor fires many times a second; only rebuild when the shown
        // heading would actually move.
        final shown = _compassHeadingDegrees;
        if (_isCompassAvailable &&
            shown != null &&
            _headingDifference(shown, smoothed) <= 2) {
          return;
        }

        setState(() {
          _isCompassAvailable = true;
          _compassHeadingDegrees = smoothed;
        });
      },
      onError: (_) {
        if (!mounted) return;
        setState(() {
          _isCompassAvailable = false;
          _compassHeadingDegrees = null;
        });
      },
    );
  }

  /// Smallest angle between two headings, in degrees (0 to 180).
  double _headingDifference(double a, double b) {
    final delta = ((a - b) % 360 + 360) % 360;
    return delta > 180 ? 360 - delta : delta;
  }

  double _smoothHeading(double current, double target, double alpha) {
    var delta = target - current;
    while (delta > 180) {
      delta -= 360;
    }
    while (delta < -180) {
      delta += 360;
    }
    return (current + (delta * alpha) + 360) % 360;
  }

  Future<void> _initConnectivityMonitoring() async {
    try {
      final initial = await _connectivity.checkConnectivity();
      final connected = await _hasUsableConnection(initial);

      if (mounted) {
        setState(() => _isOfflineMode = !connected);
      }

      if (!connected && mounted) {
        _showOfflineBanner();
      }

      _connectivitySubscription?.cancel();
      _connectivitySubscription =
          _connectivity.onConnectivityChanged.listen((results) async {
        final nowConnected = await _hasUsableConnection(results);
        final wasOffline = _isOfflineMode;

        if (!mounted) return;
        setState(() => _isOfflineMode = !nowConnected);

        if (!nowConnected) {
          _showOfflineBanner();
          return;
        }

        if (wasOffline) {
          ScaffoldMessenger.of(context).hideCurrentMaterialBanner();
          await _syncPendingSessionsSilently();
        }
      });
    } catch (_) {
      // If connectivity plugin is unavailable, fallback to request/exception flow.
    }
  }

  Future<bool> _hasUsableConnection(List<ConnectivityResult> results) {
    return NetworkStatusService.hasUsableConnection(results);
  }

  void _showOfflineBanner() {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentMaterialBanner();
    messenger.showMaterialBanner(
      MaterialBanner(
        content: const Text(
          'Offline - your job is saved on this device and will sync when you are back online.',
        ),
        actions: [
          TextButton(
            onPressed: () => messenger.hideCurrentMaterialBanner(),
            child: const Text('Dismiss'),
          ),
        ],
      ),
    );
  }

  Future<void> _syncPendingSessionsSilently() async {
    try {
      final supabase = context.read<SupabaseService>();
      // Skip syncing the current session's in-progress draft. Sending an
      // incomplete record to Supabase would delete the local copy from Hive
      // and leave a partial row with no end_time in the database.
      await OfflineSessionService().syncPendingSessions(
        supabase,
        skipSessionId: _isSessionEnded ? null : widget.sessionId,
      );
    } catch (_) {
      // Keep queued sessions for later sync.
    }
  }

  Future<void> _primeCurrentLocation({bool forceRecenter = false}) async {
    try {
      final position = await context.read<MapService>().getCurrentPosition();
      if (!mounted || position == null) return;

      setState(() {
        _latitude = position.latitude;
        _longitude = position.longitude;
        _accuracy = position.accuracy;
      });

      if (_mapBounds == null || forceRecenter) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          // Center on the fix without zooming out of a small field that
          // the map has already fitted.
          _mapController.move(
            LatLng(position.latitude, position.longitude),
            math.max(17.0, _mapController.camera.zoom),
          );
        });
      }
    } catch (_) {
      // Leave the camera at the map bounds when GPS is unavailable.
    }
  }

  Future<void> _checkRawGnssSupport() async {
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    if (!isAndroid) {
      if (!mounted) return;
      setState(() {
        _isRawGnssSupported = false;
        _isCheckingGnssSupport = false;
      });
      return;
    }

    bool supported = false;
    try {
      supported =
          await _gnssSupportChannel.invokeMethod<bool>('isRawGnssAvailable') ??
              false;
    } catch (_) {
      // Fallback when native channel is unavailable in this build.
      supported = false;
    }

    if (!supported) {
      supported = await _probeRawGnssStreamSupport();
    }

    if (!mounted) return;
    setState(() {
      _isRawGnssSupported = supported;
      _isCheckingGnssSupport = false;
    });
  }

  bool get _canUseHighPrecisionMode {
    // On web we cannot access native raw GNSS channels, but we can still
    // tighten sampling cadence/filters for better mobile-browser precision.
    return defaultTargetPlatform == TargetPlatform.android || kIsWeb;
  }

  Future<bool> _probeRawGnssStreamSupport() async {
    if (defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      final event = await _rawGnssEventChannel
          .receiveBroadcastStream()
          .first
          .timeout(const Duration(seconds: 2));
      return event != null;
    } catch (_) {
      return false;
    }
  }

  Future<void> _loadOrthomosaicUrl(String? stored) async {
    final url = await StorageService.orthomosaicDisplayUrl(stored);
    if (!mounted || _property?.orthomosaicUrl != stored) return;
    setState(() => _orthomosaicDisplayUrl = url);
  }

  Future<void> _loadPropertyMapData() async {
    try {
      final supabase = context.read<SupabaseService>();
      final property = await supabase.fetchProperty(widget.propertyId);

      if (!mounted) return;

      if (property == null) {
        _applyDraftMapLayers();
        return;
      }

      final mapPoints = _extractGeoPoints(property.mapGeojson);
      final bounds = _buildBounds(mapPoints);
      final exclusionPolygons =
          _buildExclusionPolygons(property.exclusionZones);
      final exclusionRings = _extractExclusionRings(property.exclusionZones);
      final exclusionRingNotes =
          _extractExclusionRingNotes(property.exclusionZones);
      final outerBoundaryRing = _extractPolygonRing(property.outerBoundary);
      final outerBoundaryDashed = _buildDashedBoundary(outerBoundaryRing);
      final specialZones = _extractSpecialZones(property.specialZones);
      final sprayableZones =
          specialZones.where((zone) => zone.isSprayable).toList();
      setState(() {
        _property = property;
        _propertyBoundary = mapPoints;
        _mapBounds = bounds;
        _exclusionPolygons = exclusionPolygons;
        _exclusionRings = exclusionRings;
        _exclusionRingNotes = exclusionRingNotes;
        _outerBoundaryRing = outerBoundaryRing;
        _outerBoundaryDashed = outerBoundaryDashed;
        _specialZones = specialZones;
        _activeZoneSelection = _resumedZoneSelection(sprayableZones);
        _isLoadingMap = false;
      });
      _loadOrthomosaicUrl(property.orthomosaicUrl);

      if (bounds != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _mapController.fitCamera(
            CameraFit.bounds(
              bounds: bounds,
              padding: const EdgeInsets.all(28),
            ),
          );
        });
      }
    } catch (e) {
      if (!mounted) return;
      final usedDraft = _applyDraftMapLayers();
      if (!usedDraft) {
        _showSnackBar(
          AppSnackBar.error('Failed to load map data. Please try again.'),
        );
      }
    }
  }

  /// Draws the no-spray zones and outer boundary saved with a resumed draft
  /// when the property itself can't be loaded. Returns true when the draft
  /// had any of them.
  bool _applyDraftMapLayers() {
    final zones = _draftExclusionZones;
    final boundary = _draftOuterBoundary;
    final special = _draftSpecialZones;
    final geojson = _draftMapGeojson;
    final hasDraftLayers = (zones != null && zones.isNotEmpty) ||
        boundary != null ||
        (special != null && special.isNotEmpty) ||
        geojson != null;
    if (!hasDraftLayers) {
      setState(() => _isLoadingMap = false);
      return false;
    }

    final exclusionPolygons = _buildExclusionPolygons(zones);
    final exclusionRings = _extractExclusionRings(zones);
    final exclusionRingNotes = _extractExclusionRingNotes(zones);
    final outerBoundaryRing = _extractPolygonRing(boundary);
    final outerBoundaryDashed = _buildDashedBoundary(outerBoundaryRing);
    final mapPoints = _extractGeoPoints(geojson);
    final mapBounds = _buildBounds(mapPoints);
    final boundaryBounds = mapBounds ?? _buildBounds(outerBoundaryRing);
    final specialZones = _extractSpecialZones(special);
    final sprayableZones =
        specialZones.where((zone) => zone.isSprayable).toList();
    setState(() {
      if (mapPoints.isNotEmpty) _propertyBoundary = mapPoints;
      if (mapBounds != null) _mapBounds = mapBounds;
      _specialZones = specialZones;
      _activeZoneSelection = _resumedZoneSelection(sprayableZones);
      _exclusionPolygons = exclusionPolygons;
      _exclusionRings = exclusionRings;
      _exclusionRingNotes = exclusionRingNotes;
      _outerBoundaryRing = outerBoundaryRing;
      _outerBoundaryDashed = outerBoundaryDashed;
      _isLoadingMap = false;
    });

    if (boundaryBounds != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _mapController.fitCamera(
          CameraFit.bounds(
            bounds: boundaryBounds,
            padding: const EdgeInsets.all(28),
          ),
        );
      });
    }
    return true;
  }

  /// The zone to spray when the map loads: the one a resumed job was on, if
  /// it still exists, otherwise every sprayable zone.
  String _resumedZoneSelection(List<_SpecialZoneOverlay> sprayableZones) {
    if (sprayableZones.isEmpty) return '';
    final saved = _draftZoneSelection;
    if (saved != null &&
        (saved == _allSprayableSelectionId ||
            sprayableZones.any((zone) => zone.id == saved))) {
      return saved;
    }
    return _allSprayableSelectionId;
  }

  /// Checks that location is on and allowed. Returns the problem, or null
  /// when the GPS stream can run. [requestPermission] asks the user when
  /// permission hasn't been decided yet; it is false on app resume so the
  /// permission prompt can't loop.
  Future<_LocationIssue?> _checkLocationAccess({
    bool requestPermission = true,
  }) async {
    try {
      final servicesOn = await Geolocator.isLocationServiceEnabled();
      if (!servicesOn) return _LocationIssue.servicesOff;

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied && requestPermission) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.deniedForever) {
        return _LocationIssue.permissionBlocked;
      }
      if (permission == LocationPermission.denied) {
        return _LocationIssue.permissionDenied;
      }
      return null;
    } catch (_) {
      // If the check itself fails, start the stream and let it report errors.
      return null;
    }
  }

  Future<void> _startTracking({bool requestPermission = true}) async {
    final generation = ++_positionStreamGeneration;
    final previousStream = _positionStream;
    _positionStream = null;
    await previousStream?.cancel();
    if (!mounted ||
        _isSessionEnded ||
        generation != _positionStreamGeneration) return;

    final issue =
        await _checkLocationAccess(requestPermission: requestPermission);
    if (!mounted ||
        _isSessionEnded ||
        generation != _positionStreamGeneration) return;
    if (issue != null) {
      setState(() => _locationIssue = issue);
      return;
    }
    if (_locationIssue != null) {
      setState(() => _locationIssue = null);
    }

    final mapService = context.read<MapService>();

    // Recenter on a fresh fix in the background; the live stream below does
    // not wait for it.
    unawaited(_primeCurrentLocation(forceRecenter: true));
    if (_isTracking && !_isSessionEnded) {
      unawaited(_enablePersistentWakelock());
    }

    // Battery-aware high accuracy: keep 1-second updates but avoid 0m noise churn.
    final intervalSeconds = _highAccuracyGnssEnabled ? 1 : 2;
    final distanceFilterMeters = _highAccuracyGnssEnabled ? 1 : 2;

    _positionStream = mapService
        .getPositionStream(
      intervalSeconds: intervalSeconds,
      distanceFilterMeters: distanceFilterMeters,
    )
        .listen(
      (Position position) {
        if (generation != _positionStreamGeneration) return;
        if (!mounted || !_isTracking || _isSessionEnded) return;

        // Discard null-island fixes (GPS returning 0,0 on init or signal loss).
        if (position.latitude.abs() < 0.001 &&
            position.longitude.abs() < 0.001) return;

        final now = DateTime.now();
        final accuracyOk = position.accuracy.isFinite &&
            position.accuracy <= _maxAcceptedAccuracyMeters;
        final rawPoint = LatLng(position.latitude, position.longitude);

        // Only fixes that pass the accuracy gate (and aren't an obvious jump)
        // feed the smoothing window, so a bad fix can't drag good ones off.
        var currentPoint = rawPoint;
        final previousGoodFixAt = _lastGoodFixAt;
        if (accuracyOk) {
          final lastGood = _lastGoodFixAt;
          final gapSeconds =
              lastGood == null ? null : now.difference(lastGood).inSeconds;
          if (gapSeconds != null && gapSeconds > _smoothingResetGapSeconds) {
            _gpsSmoothingBuffer.clear();
          }
          // Signal just came back after a long weak spell: that time was not
          // "standing still", so restart the inactivity clock.
          if (gapSeconds == null || gapSeconds > 30) {
            _lastMovementAt = now;
          }
          _lastGoodFixAt = now;
          if (!_looksLikeGpsJump(rawPoint, now)) {
            currentPoint = _smoothedGpsPoint(rawPoint);
          }
        }

        final inMapBounds = _isPointInsideMapBounds(currentPoint);
        final insideOuterBoundary = _isInsideOuterBoundary(currentPoint);
        final insideNoSprayZone = _isInsideAnyExclusion(currentPoint);
        final insideActiveZone = _isInsideActiveSprayZone(currentPoint);
        var recordedPoint = false;

        setState(() {
          _latitude = position.latitude;
          _longitude = position.longitude;
          _accuracy = position.accuracy.isFinite ? position.accuracy : 0;
          _gpsWeak = !accuracyOk;
          if (inMapBounds &&
              insideOuterBoundary &&
              insideActiveZone &&
              !insideNoSprayZone &&
              _shouldRecordPathPoint(position, smoothed: currentPoint)) {
            final heading = _effectiveReachHeadingDegrees();
            // A long gap or a big hop since the last point starts a new
            // segment, so the straight bridge isn't counted as coverage.
            // The gap is timed from the last good GPS fix, not the last
            // recorded point: slow walking can take well over 10 seconds
            // between recorded points without any signal being lost.
            var startsSegment = false;
            if (_paths.isNotEmpty) {
              final last = _paths.last;
              final fixGapSeconds = previousGoodFixAt == null
                  ? 0
                  : now.difference(previousGoodFixAt).inSeconds;
              final hopMeters = Geolocator.distanceBetween(
                last.latitude,
                last.longitude,
                currentPoint.latitude,
                currentPoint.longitude,
              );
              startsSegment = _breakSegmentAtNextPoint ||
                  hopMeters > _segmentGapMeters ||
                  (fixGapSeconds > _segmentGapSeconds &&
                      hopMeters > _dropoutHopMeters);
            }
            _breakSegmentAtNextPoint = false;
            // Store the smoothed coordinate so the rendered path is clean
            // even when the raw GPS signal jitters between consecutive fixes.
            final pathPoint = TrackingPath(
              latitude: currentPoint.latitude,
              longitude: currentPoint.longitude,
              accuracy: position.accuracy,
              timestamp: now,
              segmentStart: startsSegment,
            );
            _paths.add(
              pathPoint,
            );
            _pathVersion++;
            _lastMovementAt = now;
            _autoPausedByInactivity = false;
            recordedPoint = true;

            if (_reachModeEnabled) {
              _reachSamples.add(
                _ReachSpraySample(
                  point: currentPoint,
                  headingDegrees: heading,
                  reachFeet: _swathWidthFeet,
                  timestamp: now,
                ),
              );
            }
          }
        });

        _updateLowProductWarningState();

        // Auto-pause only counts time with a usable signal: weak GPS (points
        // rejected for accuracy) is not the same as standing still.
        if (!recordedPoint && accuracyOk) {
          final baseline = _lastMovementAt ?? _sessionStartedAt;
          if (now.difference(baseline).inSeconds >= _autoPauseInactivitySeconds) {
            _autoPauseForInactivity();
            return;
          }
        }

        // Save the job on the device as it goes (throttled), online or not,
        // so a crash or a killed app doesn't lose the path.
        _persistOfflineDraft();

        if (!inMapBounds && !_outOfBoundsNoticeShown && _mapBounds != null) {
          _outOfBoundsNoticeShown = true;
          _showSnackBar(
            AppSnackBar.warning(
              "You're outside the map area. Your path is kept to the edge of the map.",
            ),
          );
        }

        if (!insideOuterBoundary && _outerBoundaryRing.isNotEmpty) {
          final lastWarning = _lastNoSprayWarning;
          final shouldShow = lastWarning == null ||
              DateTime.now().difference(lastWarning).inSeconds >= 8;
          if (shouldShow) {
            _lastNoSprayWarning = DateTime.now();
            _showSnackBar(
              AppSnackBar.warning(
                "Outside the outer boundary. Your path isn't counted until you're back inside.",
              ),
            );
          }
        }

        if (!insideActiveZone && _sprayableZones().isNotEmpty) {
          final lastWarning = _lastNoSprayWarning;
          final shouldShow = lastWarning == null ||
              DateTime.now().difference(lastWarning).inSeconds >= 8;
          if (shouldShow) {
            _lastNoSprayWarning = DateTime.now();
            final active = _activeSprayableZone();
            final message = active != null
                ? 'Outside ${active.name}. Move back into the selected spray zone.'
                : "Outside the spray zones. Your path isn't counted until you're back in one.";
            _showSnackBar(AppSnackBar.warning(message));
          }
        }

        if (insideNoSprayZone) {
          final lastWarning = _lastNoSprayWarning;
          final shouldShow = lastWarning == null ||
              DateTime.now().difference(lastWarning).inSeconds >= 8;
          if (shouldShow) {
            _lastNoSprayWarning = DateTime.now();
            final note = _exclusionNoteForPoint(currentPoint);
            if (note != null && note.isNotEmpty) {
              HapticFeedback.heavyImpact();
              _showSnackBar(
                AppSnackBar.warning(
                  'Entering a no-spray zone: $note',
                ),
              );
            } else {
              _showSnackBar(
                AppSnackBar.warning(
                  'Entering a no-spray area. That point was not counted.',
                ),
              );
            }
          }
        }
      },
      onError: (Object e) {
        if (generation != _positionStreamGeneration) return;
        _handlePositionStreamError(e);
      },
    );
  }

  /// True when [point] is more than [_maxGpsJumpMeters] from the last
  /// recorded point within 3 seconds: almost certainly a satellite glitch.
  bool _looksLikeGpsJump(LatLng point, DateTime now) {
    if (_paths.isEmpty) return false;
    final last = _paths.last;
    final elapsedSeconds = now.difference(last.timestamp).inSeconds;
    if (elapsedSeconds > 3) return false;
    final movedMeters = Geolocator.distanceBetween(
      last.latitude,
      last.longitude,
      point.latitude,
      point.longitude,
    );
    return movedMeters > _maxGpsJumpMeters;
  }

  void _autoPauseForInactivity() {
    if (!_isTracking || _isSessionEnded) return;

    setState(() {
      _isTracking = false;
      _autoPausedByInactivity = true;
    });

    // Release wakelock while idle — the screen doesn't need to stay on when
    // the device is in a pocket after inactivity.
    _disablePersistentWakelock();

    _showSnackBar(
      AppSnackBar.warning(
        'Auto-paused after no movement for 3 minutes. Tap Resume to continue.',
      ),
    );
    _persistOfflineDraft(force: true);
  }

  /// Returns true when the GPS fix is acceptable and the movement is real.
  ///
  /// [smoothed] is the rolling-average position already computed by
  /// [_smoothedGpsPoint]; we compare against it rather than the raw fix so
  /// jump detection isn't fooled by per-fix jitter.
  bool _shouldRecordPathPoint(Position position, {LatLng? smoothed}) {
    final accuracy =
        position.accuracy.isFinite ? position.accuracy.clamp(0.0, 100.0) : 100.0;

    // 1. Accuracy gate — reject fixes worse than 8 m to prevent drift lines.
    if (accuracy > _maxAcceptedAccuracyMeters) return false;

    if (_paths.isEmpty) return true;

    final last = _paths.last;
    final candidate = smoothed ?? LatLng(position.latitude, position.longitude);
    final movedMeters = Geolocator.distanceBetween(
      last.latitude,
      last.longitude,
      candidate.latitude,
      candidate.longitude,
    );

    final elapsedSeconds =
        math.max(1, DateTime.now().difference(last.timestamp).inSeconds);

    // 2. GPS ghost / jump guard — a point that jumps >15 m in ≤3 s is almost
    //    certainly a satellite glitch, not real walking.  Drop it so no long
    //    straight line is drawn across the map.
    if (movedMeters > _maxGpsJumpMeters && elapsedSeconds <= 3) return false;

    final speedFromSensor = (position.speed.isFinite && position.speed > 0)
        ? position.speed
        : 0.0;
    final speedMps = math.max(speedFromSensor, movedMeters / elapsedSeconds);

    final speedThreshold = _highAccuracyGnssEnabled
        ? _highPrecisionStationarySpeedThresholdMps
        : _stationarySpeedThresholdMps;
    final extraGuard = _highAccuracyGnssEnabled
        ? _highPrecisionStationaryExtraMovementMeters
        : _stationaryExtraMovementMeters;

    // 3. Stationary drift guard — ignore tiny wiggles while standing still.
    final likelyStationary = speedMps < speedThreshold;
    final noiseFloor = accuracy
        .clamp(_minAccuracyNoiseFloorMeters, _maxAccuracyNoiseFloorMeters)
        .toDouble();
    return movedMeters >= noiseFloor + (likelyStationary ? extraGuard : 0);
  }

  void _handlePositionStreamError(Object error) {
    if (!mounted || _isSessionEnded) return;

    // Location turned off or permission taken away mid-job: show the
    // blocking card with a way to fix it instead of a vague GPS warning.
    _LocationIssue? issue;
    if (error is LocationServiceDisabledException) {
      issue = _LocationIssue.servicesOff;
    } else if (error is PermissionDeniedException) {
      issue = _LocationIssue.permissionDenied;
    }
    if (issue != null) {
      final stream = _positionStream;
      _positionStream = null;
      _positionStreamGeneration++;
      unawaited(stream?.cancel());
      setState(() => _locationIssue = issue);
      return;
    }

    final now = DateTime.now();
    if (_lastGpsErrorAt != null &&
        now.difference(_lastGpsErrorAt!).inSeconds < 12) return;
    _lastGpsErrorAt = now;
    _showSnackBar(AppSnackBar.error(
      'GPS signal unstable. Move to open sky or check location permissions.',
    ));
  }

  /// Saves the in-progress job on the device (online or offline), so the
  /// path survives a crash or the app being killed. Throttled unless [force].
  Future<void> _persistOfflineDraft({bool force = false}) async {
    if (_isSessionEnded) return;
    if (!mounted) return;

    final now = DateTime.now();
    if (!force && _lastOfflineSnapshotAt != null) {
      final elapsed = now.difference(_lastOfflineSnapshotAt!).inSeconds;
      final minGap = _isOfflineMode
          ? _draftSaveIntervalSecondsOffline
          : _draftSaveIntervalSecondsOnline;
      if (elapsed < minGap) return;
    }

    _lastOfflineSnapshotAt = now;

    try {
      final supabase = context.read<SupabaseService>();
      final payload = <String, dynamic>{
        'id': widget.sessionId,
        'property_id': widget.propertyId,
        if (supabase.currentUserId != null) 'user_id': supabase.currentUserId,
        'start_time': _sessionStartedAt.toUtc().toIso8601String(),
        'coverage_percent': _liveCoveragePercent(fresh: true),
        'paths': _paths.map((p) => p.toJson()).toList(),
        // No proof_pdf_url here: a null would clear a stored PDF on sync.
        if (_rawGnssObsContent != null) 'raw_gnss_data': _rawGnssObsContent,
        'swath_width_feet': _swathWidthFeet,
        'tank_capacity_gallons': _tankCapacityGallons,
        'application_rate_per_acre': _applicationRatePerAcre,
        'application_rate_unit': _applicationRateUnit,
        'chemical_cost_per_unit': _chemicalCostPerUnit,
        'overlap_threshold': widget.overlapThreshold,
        'created_at': _sessionStartedAt.toUtc().toIso8601String(),
        // Local only (not a database column): time actually spent tracking,
        // so a resumed job doesn't count the time the app was closed.
        'elapsed_seconds': _elapsedSeconds,
        // Local only: lets the dashboard name a resumed job even when the
        // property isn't in its list.
        'property_name': widget.propertyName,
        // Context kept locally for resilient replay/debug.
        'exclusion_zones':
            _property?.exclusionZones ?? _draftExclusionZones,
        'recommended_path': _property?.recommendedPath,
        'outer_boundary': _property?.outerBoundary ?? _draftOuterBoundary,
        'special_zones': _property?.specialZones ?? _draftSpecialZones,
        'map_geojson': _property?.mapGeojson ?? _draftMapGeojson,
        'active_zone_selection': _activeZoneSelection,
        'is_completed': false,
      };

      await OfflineSessionService().enqueueSession(payload);
    } catch (_) {
      // Continue tracking even if draft persistence fails.
    }
  }

  void _startElapsedTimer() {
    _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_isSessionEnded || !mounted) {
        timer.cancel();
        return;
      }

      if (!mounted) {
        timer.cancel();
        return;
      }

      // Don't count time while GPS is blocked (location off / not allowed).
      if (_isTracking && _locationIssue == null) {
        setState(() => _elapsedSeconds++);
      }
    });
  }

  void _togglePause() {
    if (_isSessionEnded) return;
    if (widget.outdoorMode) HapticFeedback.mediumImpact();
    setState(() {
      _isTracking = !_isTracking;
      if (_isTracking) {
        // Clear stale positions so the first fix after resume isn't blended
        // with pre-pause coordinates (avoids phantom teleport lines).
        _gpsSmoothingBuffer.clear();
        _breakSegmentAtNextPoint = true;
        _autoPausedByInactivity = false;
        // Restart the inactivity clock on every resume; keeping the old
        // value would auto-pause again on the very next fix.
        _lastMovementAt = DateTime.now();
        // Re-enable wakelock when resuming.
        unawaited(_enablePersistentWakelock());
      } else {
        // Release wakelock while paused — user is reviewing, not walking.
        _disablePersistentWakelock();
      }
    });
    // GPS can be off here (after a failed save, or location was blocked);
    // start it again on resume.
    if (_isTracking && _positionStream == null) {
      unawaited(_startTracking());
    }
    // Save right away on pause, so the draft holds everything recorded so
    // far even if the app is closed while paused.
    if (!_isTracking) {
      unawaited(_persistOfflineDraft(force: true));
    }
  }

  void _undoLast30Seconds() {
    if (_isSessionEnded || _paths.isEmpty) {
      return;
    }

    final cutoff = DateTime.now().subtract(const Duration(seconds: 30));
    final before = _paths.length;

    setState(() {
      _paths.removeWhere((point) => point.timestamp.isAfter(cutoff));
      _reachSamples.removeWhere((sample) => sample.timestamp.isAfter(cutoff));
      // Undo is activity too; don't let it trigger an instant auto-pause.
      _lastMovementAt = DateTime.now();
      _autoPausedByInactivity = false;
      // Clear smoothing buffer so next GPS fix isn't blended with undone
      // positions, and bump the cache version so stats are recalculated.
      _gpsSmoothingBuffer.clear();
      _breakSegmentAtNextPoint = true;
      _pathVersion++;
    });

    final removed = before - _paths.length;
    if (removed <= 0) {
      _showSnackBar(
          AppSnackBar.info('Nothing to undo in the last 30 seconds.'));
      return;
    }

    _showSnackBar(
      AppSnackBar.success(
          'Undid $removed recent point${removed == 1 ? '' : 's'}.'),
    );
    _persistOfflineDraft(force: true);
  }

  Future<void> _onCancelJobPressed() async {
    if (_isSessionEnded || _isSaving || _cancelDialogOpen) return;

    _cancelDialogOpen = true;
    final abandon = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Abandon this job?'),
        content: const Text(
          'The path recorded so far will be deleted and the job will not be '
          'saved. This can\'t be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Continue tracking'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Abandon job'),
          ),
        ],
      ),
    );
    _cancelDialogOpen = false;

    if (abandon != true || !mounted || _isSessionEnded || _isSaving) return;
    await _abandonCurrentJob();
  }

  Future<void> _abandonCurrentJob() async {
    final supabase = context.read<SupabaseService>();
    _positionStreamGeneration++;
    setState(() {
      _isTracking = false;
      _isSessionEnded = true;
      _paths.clear();
      _reachSamples.clear();
      _rawGnssObsLines.clear();
      _rawGnssObsContent = null;
      _pathVersion++;
    });

    _disablePersistentWakelock();

    await _positionStream?.cancel();
    await _stopRawGnssCapture();

    // The local copy is removed only once the server row is cleared, so an
    // offline abandon can't leave an "In progress" job on the server.
    var cleared = false;
    try {
      cleared = await OfflineSessionService()
          .abandonSession(supabase, widget.sessionId);
    } catch (_) {
      // The job stays hidden here and a later sync clears it.
    }

    if (!mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      cleared
          ? AppSnackBar.success('Job abandoned')
          : AppSnackBar.info(
              'Job removed from this phone. It will be cleared from your '
              'account when you\'re back online.'),
    );

    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  Future<void> _setHighAccuracyGnssEnabled(bool enabled) async {
    if (!_canUseHighPrecisionMode) return;

    setState(() {
      _highAccuracyGnssEnabled = enabled;
      if (!enabled) {
        _rawGnssObsLines.clear();
        _rawGnssObsContent = null;
      }
    });

    // Restart the position stream so cadence/filter settings apply immediately.
    if (!_isSessionEnded) {
      unawaited(_startTracking());
    }

    if (enabled && _isRawGnssSupported) {
      await _startRawGnssCapture();
    } else {
      await _stopRawGnssCapture();
    }
  }

  Future<void> _startRawGnssCapture() async {
    await _rawGnssSubscription?.cancel();
    _rawGnssSubscription = null;

    try {
      _rawGnssSubscription =
          _rawGnssEventChannel.receiveBroadcastStream().listen(
        (event) {
          final obsLine = _rawEventToObsLine(event);
          if (obsLine != null && obsLine.isNotEmpty) {
            _rawGnssObsLines.add(obsLine);
          }
        },
        onError: (_) {
          // Keep normal GPS behavior if raw GNSS stream is unavailable.
        },
      );
    } catch (_) {
      // Keep normal GPS behavior if raw GNSS stream is unavailable.
    }
  }

  Future<void> _stopRawGnssCapture() async {
    await _rawGnssSubscription?.cancel();
    _rawGnssSubscription = null;
  }

  String? _rawEventToObsLine(dynamic event) {
    if (event is! Map) return null;
    final data = Map<String, dynamic>.from(event);

    final time = (data['timeNanos'] ?? data['time'] ?? '').toString();
    final svid = (data['svid'] ?? data['satelliteId'] ?? '').toString();
    final cn0 = (data['cn0DbHz'] ?? data['cn0'] ?? '').toString();
    final pr =
        (data['pseudorangeMeters'] ?? data['pseudorange'] ?? '').toString();
    final doppler =
        (data['pseudorangeRateMetersPerSecond'] ?? data['doppler'] ?? '')
            .toString();
    final carrier =
        (data['carrierPhase'] ?? data['accumulatedDeltaRangeMeters'] ?? '')
            .toString();

    if (time.isEmpty && svid.isEmpty && cn0.isEmpty) return null;
    return '$time,$svid,$cn0,$pr,$doppler,$carrier';
  }

  String _buildObsContent() {
    final now = DateTime.now().toUtc();
    final header = <String>[
      '     3.03           OBSERVATION DATA    M                   RINEX VERSION / TYPE',
      '${'CoverTrack'.padRight(20)}${''.padRight(40)}PGM / RUN BY / DATE',
      'Use free RTKLIB software + nearby CORS data for 10-50 cm accuracy COMMENT',
      '${now.year.toString().padLeft(4)}${now.month.toString().padLeft(3)}${now.day.toString().padLeft(3)}${now.hour.toString().padLeft(3)}${now.minute.toString().padLeft(3)}${now.second.toString().padLeft(3)}     GPS         TIME OF FIRST OBS',
      '                                                            END OF HEADER',
      '# session_id=${widget.sessionId}',
      '# property_id=${widget.propertyId}',
      '# columns=time,svid,cn0DbHz,pseudorangeMeters,doppler,carrierPhase',
    ];

    if (_rawGnssObsLines.isEmpty) {
      return [...header, '# No raw GNSS events captured in this session.']
          .join('\n');
    }

    return [...header, ..._rawGnssObsLines].join('\n');
  }

  Future<void> _showPostProcessingInstructions(String filePath) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Post-Processing Export Ready'),
        content: SelectableText(
          'Saved .obs file:\n$filePath\n\n'
          'Use free RTKLIB software + nearby CORS data for 10-50 cm accuracy.\n\n'
          'Steps:\n'
          '1. Copy the .obs file from app storage.\n'
          '2. Download nearby CORS/base station RINEX.\n'
          '3. Run RTKLIB post-processing (RTKPOST).\n'
          '4. Use corrected track for final reporting.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  // ignore: unused_element
  Future<void> _exportForPostProcessing() async {
    try {
      final content = _rawGnssObsContent ?? _buildObsContent();
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final file = File(
        '${Directory.systemTemp.path}${Platform.pathSeparator}covertrack_${widget.sessionId}_$timestamp.obs',
      );

      await file.writeAsString(content, flush: true);
      await _showPostProcessingInstructions(file.path);
    } catch (e) {
      if (!mounted) return;
      _showSnackBar(
        AppSnackBar.error('Failed to export the .obs file.'),
      );
    }
  }

  Future<void> _showSessionCompleteActions({
    required double distance,
    required double coverage,
    bool savedOffline = false,
    bool isPartial = false,
  }) async {
    if (!mounted) return;

    final summary = _sessionSummary ?? _buildSessionSummary();
    // Same distance x swath figure the dashboard and analytics show.
    final acresCovered = SessionStats.acresTreated(
      TrackingSession(
        id: widget.sessionId,
        propertyId: widget.propertyId,
        userId: '',
        startTime: _sessionStartedAt,
        paths: List<TrackingPath>.of(_paths),
        swathWidthFeet: _swathWidthFeet,
        createdAt: _sessionStartedAt,
      ),
    );

    final result = await Navigator.push<JobSummaryResult>(
      context,
      MaterialPageRoute(
        builder: (_) => JobSummaryScreen(
          propertyName: widget.propertyName,
          propertyId: widget.propertyId,
          sessionId: widget.sessionId,
          acresCovered: acresCovered,
          coveragePercent: coverage,
          timeTakenSeconds: _elapsedSeconds,
          overlapPercent: summary.overlapPercent,
          estimatedChemicalUsed: summary.estimatedProductUsed,
          potentialSavings: summary.overlapPercent > 15
              ? summary.overlapSavingsEstimate
              : null,
          applicationRateUnit: summary.applicationRateUnit,
        ),
      ),
    );

    if (!mounted) return;

    if (result == null) {
      // Summary closed with the back button. The job is already saved, so
      // leave the tracking screen rather than strand the user on it.
      _showSnackBar(
        AppSnackBar.success(
          savedOffline
              ? 'Job saved on this device. It will sync when you are back online.'
              : 'Job saved.',
        ),
      );
      Navigator.pop(context);
      return;
    }

    final mergedChecklist =
        Map<String, dynamic>.from(summary.checklistData ?? <String, dynamic>{});
    if (result.notes.isNotEmpty) {
      mergedChecklist['job_summary_notes'] = result.notes;
    }
    if (result.photoUrl != null && result.photoUrl!.isNotEmpty) {
      mergedChecklist['job_summary_photo_url'] = result.photoUrl;
    }

    if (mergedChecklist.isNotEmpty) {
      _sessionSummary = summary.copyWith(checklistData: mergedChecklist);
      final queued = _queuedCompletionPayload;
      if (savedOffline && queued != null) {
        // The job is waiting in the offline queue; add the notes/photo to
        // that saved copy so they sync with it instead of being lost.
        final updated = <String, dynamic>{
          ...queued,
          'checklist_data': mergedChecklist,
        };
        try {
          await OfflineSessionService().enqueueSession(updated);
          _queuedCompletionPayload = updated;
        } catch (_) {
          if (mounted) {
            _showSnackBar(
              AppSnackBar.warning(
                'Notes and photo could not be saved with the job. They will still be in the PDF.',
              ),
            );
          }
        }
      } else if (!savedOffline) {
        try {
          final supabase = context.read<SupabaseService>();
          await supabase.updateSessionChecklistData(
            sessionId: widget.sessionId,
            checklistData: mergedChecklist,
          );
        } catch (_) {
          if (mounted) {
            _showSnackBar(
              AppSnackBar.warning(
                'Notes and photo could not sync yet. They will still be in the PDF.',
              ),
            );
          }
        }
      }
    }

    if (!mounted) return;

    if (savedOffline) {
      _showSnackBar(
        AppSnackBar.warning(
          'Offline: job saved on this device. It will sync when you are back online.',
        ),
      );
    }

    if (result.discard || !result.generatePdf) {
      // "Discard" on the summary only skips the PDF. The job itself is
      // already saved, so just close.
      if (!savedOffline) {
        _showSnackBar(AppSnackBar.success('Job saved. No PDF was created.'));
      }
      Navigator.pop(context);
      return;
    }

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ExportScreen(
          sessionId: widget.sessionId,
          propertyId: widget.propertyId,
          propertyName: widget.propertyName,
          paths: _paths,
          coverage: coverage,
          distance: distance,
          acresCovered: acresCovered,
          timeTakenSeconds: _elapsedSeconds,
          summaryNotes: result.notes,
          summaryPhotoUrl: result.photoUrl,
          overlapPercent: summary.overlapPercent,
          estimatedChemicalUsed: summary.estimatedProductUsed,
          potentialSavings: summary.overlapPercent > 15
              ? summary.overlapSavingsEstimate
              : null,
          applicationRateUnit: summary.applicationRateUnit,
          // A job saved offline isn't on the server yet, so the PDF uses
          // the phone's copy for times, checklist and no-spray zones.
          localSession: TrackingSession(
            id: widget.sessionId,
            propertyId: widget.propertyId,
            userId: '',
            startTime: _sessionStartedAt,
            endTime: _paths.isNotEmpty ? _paths.last.timestamp : DateTime.now(),
            paths: List<TrackingPath>.of(_paths),
            swathWidthFeet: _swathWidthFeet,
            createdAt: _sessionStartedAt,
            partialCompletionReason:
                summary.partialCompletionReason,
            checklistData: summary.checklistData,
          ),
          localProperty: _property,
        ),
      ),
    ).then((_) {
      if (mounted) Navigator.pop(context);
    });
  }

  /// Extra columns written when a job is completed online. Includes the
  /// swath width so the dashboard and PDF use the width actually tracked.
  Map<String, dynamic> _completionExtraData(_SessionSummary summary) {
    return {
      ...summary.toSessionExtraData(),
      'swath_width_feet': _swathWidthFeet,
      'active_seconds': _elapsedSeconds,
    };
  }

  /// Full completed-job record for the offline queue (synced later).
  Map<String, dynamic> _buildCompletedJobPayload({
    required SupabaseService supabase,
    required double coverage,
    required String? rawObs,
    required _SessionSummary summary,
  }) {
    return <String, dynamic>{
      'id': widget.sessionId,
      'property_id': widget.propertyId,
      if (supabase.currentUserId != null) 'user_id': supabase.currentUserId,
      'start_time': _sessionStartedAt.toUtc().toIso8601String(),
      'end_time': DateTime.now().toUtc().toIso8601String(),
      'coverage_percent': coverage,
      'paths': _paths.map((p) => p.toJson()).toList(),
      // No proof_pdf_url or null raw_gnss_data here: a null would clear a
      // value already stored on the server when the queue syncs.
      if (rawObs != null) 'raw_gnss_data': rawObs,
      'swath_width_feet': _swathWidthFeet,
      'tank_capacity_gallons': _tankCapacityGallons,
      'application_rate_per_acre': _applicationRatePerAcre,
      'application_rate_unit': _applicationRateUnit,
      'chemical_cost_per_unit': _chemicalCostPerUnit,
      'overlap_threshold': widget.overlapThreshold,
      'created_at': _sessionStartedAt.toUtc().toIso8601String(),
      'elapsed_seconds': _elapsedSeconds,
      'exclusion_zones': _property?.exclusionZones ?? _draftExclusionZones,
      'recommended_path': _property?.recommendedPath,
      'outer_boundary': _property?.outerBoundary ?? _draftOuterBoundary,
      'is_completed': true,
      ..._completionExtraData(summary),
    };
  }

  /// Ends tracking: stops GPS, releases the wakelock and marks the job as
  /// saving. Returns false if a stop is already under way.
  Future<bool> _beginEndingSession() async {
    if (_isSessionEnded || _isSaving) return false;
    _positionStreamGeneration++;
    setState(() {
      _isTracking = false;
      _isSessionEnded = true;
      _isSaving = true;
    });

    // Session is over — release the screen wakelock so OS can manage power.
    _disablePersistentWakelock();

    final stream = _positionStream;
    _positionStream = null;
    await stream?.cancel();
    await _stopRawGnssCapture();
    return true;
  }

  void _finishSaving() {
    if (!mounted) return;
    setState(() => _isSaving = false);
  }

  /// Asks before ending the job, from Back or the Stop button, so a
  /// stray tap (gloves, one hand) doesn't end tracking early.
  Future<void> _confirmStopFromBack({bool fromStopButton = false}) async {
    if (_isSessionEnded || _isSaving || _stopDialogOpen) return;
    _stopDialogOpen = true;
    final stop = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Stop and save this job?'),
        content: Text(
          fromStopButton
              ? 'Tracking ends and your path is saved. The job summary opens next.'
              : 'Leaving now ends tracking. Your path will be saved and the job summary opens next.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Keep tracking'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Stop and save'),
          ),
        ],
      ),
    );
    _stopDialogOpen = false;
    if (stop == true && mounted) {
      await _stopTracking();
    }
  }

  Future<void> _stopTracking() async {
    if (_isSessionEnded || _isSaving) return;
    if (widget.outdoorMode) HapticFeedback.heavyImpact();
    if (!await _beginEndingSession()) return;
    if (!mounted) return;

    if (_isOfflineMode) {
      await _saveSessionOfflineAndComplete();
      return;
    }

    final supabase = context.read<SupabaseService>();
    final mapService = context.read<MapService>();
    final distance = mapService.calculateDistanceMiles(_paths);
    final coverage = _liveCoveragePercent(fresh: true);
    final rawObs = _highAccuracyGnssEnabled ? _buildObsContent() : null;
    final summary = _buildSessionSummary();
    _rawGnssObsContent = rawObs;
    _sessionSummary = summary;

    try {
      // A hung request falls into the offline queue below instead of
      // leaving the user stuck on "Saving".
      await supabase
          .updateSessionPaths(widget.sessionId, _paths)
          .timeout(_onlineSaveTimeout);
      await supabase
          .completeTrackingSession(
            sessionId: widget.sessionId,
            coveragePercent: coverage,
            rawGnssData: rawObs,
            extraData: _completionExtraData(summary),
          )
          .timeout(_onlineSaveTimeout);
    } catch (e) {
      // Couldn't reach the server: keep the finished job in the offline
      // queue so it syncs later.
      final payload = _buildCompletedJobPayload(
        supabase: supabase,
        coverage: coverage,
        rawObs: rawObs,
        summary: summary,
      );
      try {
        await OfflineSessionService().enqueueSession(payload);
        _queuedCompletionPayload = payload;
      } catch (_) {
        // Neither the server nor the device took it. Don't claim it's
        // saved: say so and let the user press Stop again.
        _finishSaving();
        if (!mounted) return;
        _showSnackBar(
          AppSnackBar.error(
            'Could not save the job. Check your connection and press Stop again.',
          ),
        );
        _reopenAfterFailedSave();
        return;
      }

      _finishSaving();
      if (!mounted) return;

      final messenger = ScaffoldMessenger.of(context);
      messenger.showMaterialBanner(
        MaterialBanner(
          content: const Text(
            'Offline - your job is saved on this device and will sync when you are back online.',
          ),
          actions: [
            TextButton(
              onPressed: () => messenger.hideCurrentMaterialBanner(),
              child: const Text('Dismiss'),
            ),
          ],
        ),
      );

      await _showSessionCompleteActions(
        distance: distance,
        coverage: coverage,
        savedOffline: true,
      );
      return;
    }

    // Saved online: drop the local in-progress draft so it can't reopen
    // this finished job later.
    try {
      await OfflineSessionService().removePendingSession(widget.sessionId);
    } catch (_) {
      // A leftover draft is harmless; it is skipped by sync.
    }

    _finishSaving();
    if (!mounted) return;
    await _showSessionCompleteActions(distance: distance, coverage: coverage);
  }

  Future<void> _saveSessionOfflineAndComplete() async {
    if (!mounted) return;

    final supabase = context.read<SupabaseService>();
    final mapService = context.read<MapService>();

    final distance = mapService.calculateDistanceMiles(_paths);
    final coverage = _liveCoveragePercent(fresh: true);
    final rawObs = _highAccuracyGnssEnabled ? _buildObsContent() : null;
    final summary = _buildSessionSummary();
    _rawGnssObsContent = rawObs;
    _sessionSummary = summary;

    final payload = _buildCompletedJobPayload(
      supabase: supabase,
      coverage: coverage,
      rawObs: rawObs,
      summary: summary,
    );

    try {
      await OfflineSessionService().enqueueSession(payload);
      _queuedCompletionPayload = payload;
    } catch (_) {
      _finishSaving();
      if (!mounted) return;
      _showSnackBar(
        AppSnackBar.error(
          'Could not save the job on this device. Please try Stop again.',
        ),
      );
      // Let the user try again: the job isn't saved anywhere new yet.
      _reopenAfterFailedSave();
      return;
    }

    _finishSaving();
    if (!mounted) return;

    _showOfflineBanner();

    await _showSessionCompleteActions(
      distance: distance,
      coverage: coverage,
      savedOffline: true,
    );
  }

  /// After a save that failed completely, put the screen back into a paused
  /// state so Stop can be pressed again (GPS stays off until Resume).
  void _reopenAfterFailedSave() {
    if (!mounted) return;
    setState(() {
      _isSessionEnded = false;
      _isTracking = false;
      _isSaving = false;
    });
    // The elapsed timer stops itself once a job ends; start it again.
    _elapsedTimer?.cancel();
    _startElapsedTimer();
  }

  Future<void> _confirmFinishPartial() async {
    if (_isSessionEnded || _isSaving) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Finish this job as partial?'),
        content: const Text(
          'Tracking stops now and the job is saved as partly done because of low product.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Keep tracking'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Finish as partial'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _savePartialSession();
    }
  }

  Future<void> _savePartialSession() async {
    if (_isSessionEnded || _isSaving) return;
    if (!await _beginEndingSession()) return;
    if (!mounted) return;

    final supabase = context.read<SupabaseService>();
    final mapService = context.read<MapService>();
    final offline = OfflineSessionService();
    final distance = mapService.calculateDistanceMiles(_paths);
    final coverage = _liveCoveragePercent(fresh: true);
    final rawObs = _highAccuracyGnssEnabled ? _buildObsContent() : null;
    final summary = _buildSessionSummary(
      partialCompletionReason: 'Low product warning',
    );
    _rawGnssObsContent = rawObs;
    _sessionSummary = summary;

    var savedOffline = _isOfflineMode;
    if (!savedOffline) {
      try {
        await supabase
            .updateSessionPaths(widget.sessionId, _paths)
            .timeout(_onlineSaveTimeout);
        await supabase
            .completeTrackingSession(
              sessionId: widget.sessionId,
              coveragePercent: coverage,
              rawGnssData: rawObs,
              extraData: _completionExtraData(summary),
            )
            .timeout(_onlineSaveTimeout);
        try {
          await offline.removePendingSession(widget.sessionId);
        } catch (_) {
          // A leftover draft is harmless; it is skipped by sync.
        }
      } catch (_) {
        // Online save failed: fall back to the offline queue below.
        savedOffline = true;
      }
    }

    if (savedOffline) {
      final payload = _buildCompletedJobPayload(
        supabase: supabase,
        coverage: coverage,
        rawObs: rawObs,
        summary: summary,
      );
      try {
        await offline.enqueueSession(payload);
        _queuedCompletionPayload = payload;
      } catch (_) {
        _finishSaving();
        if (!mounted) return;
        _showSnackBar(
          AppSnackBar.error(
            'Could not save the partial job. Please try again.',
          ),
        );
        _reopenAfterFailedSave();
        return;
      }
    }

    _finishSaving();
    if (!mounted) return;
    await _showSessionCompleteActions(
      distance: distance,
      coverage: coverage,
      savedOffline: savedOffline,
      isPartial: true,
    );
  }

  // ignore: unused_element
  Future<Map<String, dynamic>?> _showTreatmentChecklistDialog() async {
    var coveredBareSoil = false;
    var avoidedGreenAreas = false;
    var noProductLeft = false;
    final notesController = TextEditingController();

    final result = await showDialog<Map<String, dynamic>?>(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Treatment checklist'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CheckboxListTile(
                  value: coveredBareSoil,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Covered all intended bare soil'),
                  onChanged: (value) =>
                      setDialogState(() => coveredBareSoil = value ?? false),
                ),
                CheckboxListTile(
                  value: avoidedGreenAreas,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Avoided all green areas'),
                  onChanged: (value) =>
                      setDialogState(() => avoidedGreenAreas = value ?? false),
                ),
                CheckboxListTile(
                  value: noProductLeft,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('No product left in tank'),
                  onChanged: (value) =>
                      setDialogState(() => noProductLeft = value ?? false),
                ),
                TextField(
                  controller: notesController,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Notes (optional)',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, {
                'skipped': true,
                'notes': notesController.text.trim(),
              }),
              child: const Text('Skip'),
            ),
            FilledButton(
              onPressed: coveredBareSoil && avoidedGreenAreas && noProductLeft
                  ? () => Navigator.pop(context, {
                        'skipped': false,
                        'covered_bare_soil': coveredBareSoil,
                        'avoided_green_areas': avoidedGreenAreas,
                        'no_product_left': noProductLeft,
                        'notes': notesController.text.trim(),
                        'completed_at': DateTime.now().toUtc().toIso8601String(),
                      })
                  : null,
              child: const Text('Save checklist'),
            ),
          ],
        ),
      ),
    );

    notesController.dispose();
    return result;
  }

  _SessionSummary _buildSessionSummary({String? partialCompletionReason}) {
    final sprayedAreaSqMeters = _estimatedSprayedAreaSqMeters();
    final uniqueCoverageSqMeters = _estimatedUniqueCoverageAreaSqMeters();
    final overlapSqMeters =
        math.max(0, sprayedAreaSqMeters - uniqueCoverageSqMeters);
    final overlapPercent = sprayedAreaSqMeters <= 0
        ? 0.0
        : (overlapSqMeters / sprayedAreaSqMeters) * 100;
    final sprayedAreaAcres = sprayedAreaSqMeters / 4046.8564224;
    final estimatedProductUsed = _applicationRatePerAcre == null
        ? null
        : sprayedAreaAcres * _applicationRatePerAcre!;
    // The tank is measured in gallons but the rate can be in ounces, so
    // convert before subtracting (128 fl oz per gallon).
    final estimatedProductUsedGallons = estimatedProductUsed == null
        ? null
        : _productAmountInGallons(estimatedProductUsed);
    final remainingProduct =
        (_tankCapacityGallons == null || estimatedProductUsedGallons == null)
            ? null
            : _tankCapacityGallons! - estimatedProductUsedGallons;
    final overlapSavingsEstimate = (_chemicalCostPerUnit == null ||
            _applicationRatePerAcre == null)
        ? null
        : (overlapSqMeters / 4046.8564224) *
            _applicationRatePerAcre! *
            _chemicalCostPerUnit!;

    return _SessionSummary(
      overlapPercent: overlapPercent.clamp(0.0, 100.0),
      overlapSavingsEstimate: overlapSavingsEstimate == null
          ? null
          : math.max(0, overlapSavingsEstimate),
      overlapThreshold: widget.overlapThreshold,
      tankCapacityGallons: _tankCapacityGallons,
      estimatedProductUsed: estimatedProductUsed,
      remainingProduct: remainingProduct,
      applicationRateUnit: _applicationRateUnit,
      partialCompletionReason: partialCompletionReason,
      checklistData: _sessionSummary?.checklistData,
    );
  }

  /// Converts an amount in the job's rate unit to gallons.
  double _productAmountInGallons(double amount) {
    return _applicationRateUnit.trim().toLowerCase() == 'oz'
        ? amount / 128.0
        : amount;
  }

  double _estimatedSprayedAreaSqMeters() {
    if (_reachModeEnabled) {
      return _reachCoveredAreaSqMeters();
    }
    if (_paths.length < 2) return 0;
    return (_distanceMiles() * 1609.34) * (_swathWidthFeet * 0.3048);
  }

  double _estimatedUniqueCoverageAreaSqMeters() {
    if (_reachModeEnabled) {
      return math.min(
        _trueCoverage().sweptAreaSqMeters,
        _estimatedSprayedAreaSqMeters(),
      );
    }

    // Ground under the swath, each spot counted once. Distance x swath
    // minus this is the ground that was sprayed more than once.
    if (_paths.length < 2) return 0;
    return _trueCoverage().sweptAreaSqMeters;
  }

  double? _remainingProductPercent() {
    final summary = _sessionSummary ?? _buildSessionSummary();
    if (summary.tankCapacityGallons == null ||
        summary.remainingProduct == null ||
        summary.tankCapacityGallons! <= 0) {
      return null;
    }
    return (summary.remainingProduct! / summary.tankCapacityGallons!) * 100;
  }

  void _updateLowProductWarningState() {
    final summary = _sessionSummary ?? _buildSessionSummary();
    final tank = summary.tankCapacityGallons;
    final remaining = summary.remainingProduct;

    if (tank == null || remaining == null || tank <= 0) {
      if (_activeLowProductThreshold != null) {
        setState(() {
          _activeLowProductThreshold = null;
        });
      }
      return;
    }

    final normalizedRemaining = remaining.clamp(0.0, tank);
    final percent = (normalizedRemaining / tank) * 100;

    int? threshold;
    if (percent <= 5) {
      threshold = 5;
    } else if (percent <= 10) {
      threshold = 10;
    } else if (percent <= 20) {
      threshold = 20;
    }

    if (_activeLowProductThreshold != threshold) {
      setState(() {
        _activeLowProductThreshold = threshold;
      });
    }

    if (threshold != null && !_triggeredLowProductThresholds.contains(threshold)) {
      _triggeredLowProductThresholds.add(threshold);
      _showSnackBar(
        AppSnackBar.warning(
          'Low product: about ${normalizedRemaining.toStringAsFixed(1)} gal left',
        ),
      );
    }
  }

  bool _isPointInsideMapBounds(LatLng point) {
    final bounds = _mapBounds;
    if (bounds == null) return true;

    final latPadding = (bounds.north - bounds.south).abs() * 0.05;
    final lngPadding = (bounds.east - bounds.west).abs() * 0.05;

    return point.latitude >= bounds.south - latPadding &&
        point.latitude <= bounds.north + latPadding &&
        point.longitude >= bounds.west - lngPadding &&
        point.longitude <= bounds.east + lngPadding;
  }

  List<LatLng> _extractGeoPoints(Map<String, dynamic>? geoJson) {
    if (geoJson == null) return [];
    final points = <LatLng>[];

    void collect(dynamic node) {
      if (node is Map<String, dynamic>) {
        if (node.containsKey('coordinates')) {
          collect(node['coordinates']);
        }
        if (node.containsKey('features') && node['features'] is List) {
          for (final feature in node['features'] as List) {
            collect(feature);
          }
        }
        if (node.containsKey('geometry')) {
          collect(node['geometry']);
        }
        return;
      }

      if (node is List) {
        if (node.length >= 2 && node[0] is num && node[1] is num) {
          final lng = (node[0] as num).toDouble();
          final lat = (node[1] as num).toDouble();
          points.add(LatLng(lat, lng));
          return;
        }

        for (final child in node) {
          collect(child);
        }
      }
    }

    collect(geoJson);
    return points;
  }

  LatLngBounds? _buildBounds(List<LatLng> points) {
    if (points.isEmpty) return null;

    var minLat = points.first.latitude;
    var maxLat = points.first.latitude;
    var minLng = points.first.longitude;
    var maxLng = points.first.longitude;

    for (final p in points) {
      if (p.latitude < minLat) minLat = p.latitude;
      if (p.latitude > maxLat) maxLat = p.latitude;
      if (p.longitude < minLng) minLng = p.longitude;
      if (p.longitude > maxLng) maxLng = p.longitude;
    }

    return LatLngBounds(
      LatLng(minLat, minLng),
      LatLng(maxLat, maxLng),
    );
  }

  List<Polygon> _buildExclusionPolygons(List<Map<String, dynamic>>? zones) {
    if (zones == null || zones.isEmpty) return [];

    final polygons = <Polygon>[];

    for (final zone in zones) {
      final polygonGeoJson = _extractExclusionPolygonGeoJson(zone);
      if (polygonGeoJson == null) continue;
      final coordinates = polygonGeoJson['coordinates'];
      if (coordinates is! List ||
          coordinates.isEmpty ||
          coordinates.first is! List) {
        continue;
      }

      final ring = coordinates.first as List;
      final points = <LatLng>[];

      for (final vertex in ring) {
        if (vertex is List && vertex.length >= 2) {
          final lng = (vertex[0] as num).toDouble();
          final lat = (vertex[1] as num).toDouble();
          points.add(LatLng(lat, lng));
        }
      }

      if (points.length >= 3) {
        polygons.add(
          Polygon(
            points: points,
            color: Colors.red.withValues(alpha: 0.18),
            borderColor: Colors.red,
            borderStrokeWidth: 1.2,
            isFilled: true,
          ),
        );
      }
    }

    return polygons;
  }

  List<List<LatLng>> _extractExclusionRings(List<Map<String, dynamic>>? zones) {
    final ringNotes = _extractExclusionRingNotes(zones);
    if (ringNotes.isEmpty) return const [];
    return ringNotes.map((entry) => entry.key).toList(growable: false);
  }

  List<MapEntry<List<LatLng>, String?>> _extractExclusionRingNotes(
    List<Map<String, dynamic>>? zones,
  ) {
    if (zones == null || zones.isEmpty) return const [];

    final ringNotes = <MapEntry<List<LatLng>, String?>>[];
    for (final zone in zones) {
      final polygonGeoJson = _extractExclusionPolygonGeoJson(zone);
      if (polygonGeoJson == null) continue;

      final ring = _extractPolygonRing(polygonGeoJson);
      if (ring.length < 3) continue;

      String? note;
      final rawNote = zone['note'];
      if (rawNote != null) {
        final normalized = rawNote.toString().trim();
        if (normalized.isNotEmpty) {
          note = normalized;
        }
      }

      ringNotes.add(MapEntry(ring, note));
    }

    return ringNotes;
  }

  Map<String, dynamic>? _extractExclusionPolygonGeoJson(
    Map<String, dynamic>? zone,
  ) {
    if (zone == null) return null;

    if (zone['type'] == 'Polygon') {
      return zone;
    }

    final polygonNode = zone['polygon'];
    if (polygonNode is Map) {
      final polygonGeoJson = Map<String, dynamic>.from(polygonNode);
      if (polygonGeoJson['type'] == 'Polygon') {
        return polygonGeoJson;
      }
    }

    return null;
  }

  List<LatLng> _extractPolygonRing(Map<String, dynamic>? geoJsonPolygon) {
    if (geoJsonPolygon == null || geoJsonPolygon['type'] != 'Polygon') {
      return const [];
    }

    final coordinates = geoJsonPolygon['coordinates'];
    if (coordinates is! List ||
        coordinates.isEmpty ||
        coordinates.first is! List) {
      return const [];
    }

    final ringCoords = coordinates.first as List;
    final ring = <LatLng>[];
    for (final vertex in ringCoords) {
      if (vertex is List && vertex.length >= 2) {
        ring.add(
          LatLng((vertex[1] as num).toDouble(), (vertex[0] as num).toDouble()),
        );
      }
    }
    return ring;
  }

  List<Polyline> _buildDashedBoundary(List<LatLng> ring) {
    if (ring.length < 2) return const [];

    final closed = List<LatLng>.from(ring);
    if (!_samePoint(closed.first, closed.last)) {
      closed.add(closed.first);
    }

    final dashed = <Polyline>[];
    for (var i = 0; i < closed.length - 1; i++) {
      if (i.isEven) {
        dashed.add(
          Polyline(
            points: [closed[i], closed[i + 1]],
            strokeWidth: 3,
            color: const Color(0xFFFBC02D),
          ),
        );
      }
    }
    return dashed;
  }

  bool _samePoint(LatLng a, LatLng b) {
    return (a.latitude - b.latitude).abs() < 1e-8 &&
        (a.longitude - b.longitude).abs() < 1e-8;
  }

  bool _isInsideOuterBoundary(LatLng point) {
    if (_outerBoundaryRing.length < 3) return true;
    return _pointInPolygon(point, _outerBoundaryRing);
  }

  bool _isInsideAnyExclusion(LatLng point) {
    for (final entry in _exclusionRingNotes) {
      if (_pointInPolygon(point, entry.key)) return true;
    }
    return false;
  }

  List<_SpecialZoneOverlay> _extractSpecialZones(
    List<Map<String, dynamic>>? zones,
  ) {
    if (zones == null || zones.isEmpty) return const [];

    final parsed = <_SpecialZoneOverlay>[];
    for (final zone in zones) {
      final polygonGeoJson = _extractExclusionPolygonGeoJson(zone);
      if (polygonGeoJson == null) continue;

      final ring = _extractPolygonRing(polygonGeoJson);
      if (ring.length < 3) continue;

      final id = (zone['id'] ?? zone['name'] ?? zone['label'] ?? ring.hashCode)
          .toString();
      final name =
          (zone['name'] ?? zone['label'] ?? 'Unnamed Zone').toString().trim();
      final type =
          (zone['type'] ?? zone['zone_type'] ?? 'sprayable').toString().trim();
      final color =
          _colorFromHex(zone['color']?.toString()) ?? const Color(0xFF2E7D32);
      final sprayableRaw = zone['sprayable'];
      final isSprayable = sprayableRaw is bool
          ? sprayableRaw
          : (type == 'sprayable' || type == 'caution');

      parsed.add(
        _SpecialZoneOverlay(
          id: id,
          name: name.isEmpty ? 'Unnamed Zone' : name,
          type: type.isEmpty ? 'sprayable' : type,
          color: color,
          isSprayable: isSprayable,
          ring: ring,
        ),
      );
    }

    return parsed;
  }

  List<_SpecialZoneOverlay> _sprayableZones() {
    return _specialZones
        .where((zone) => zone.isSprayable)
        .toList(growable: false);
  }

  _SpecialZoneOverlay? _activeSprayableZone() {
    if (_activeZoneSelection.isEmpty ||
        _activeZoneSelection == _allSprayableSelectionId) {
      return null;
    }

    for (final zone in _specialZones) {
      if (zone.id == _activeZoneSelection && zone.isSprayable) {
        return zone;
      }
    }
    return null;
  }

  bool _isInsideActiveSprayZone(LatLng point) {
    final sprayable = _sprayableZones();
    if (sprayable.isEmpty) {
      return true;
    }

    final active = _activeSprayableZone();
    if (active != null) {
      return _pointInPolygon(point, active.ring);
    }

    for (final zone in sprayable) {
      if (_pointInPolygon(point, zone.ring)) {
        return true;
      }
    }
    return false;
  }

  Color? _colorFromHex(String? hex) {
    if (hex == null || hex.isEmpty) return null;
    final cleaned = hex.replaceAll('#', '').trim();
    if (cleaned.length != 6) return null;
    final parsed = int.tryParse(cleaned, radix: 16);
    if (parsed == null) return null;
    return Color(0xFF000000 | parsed);
  }

  String? _exclusionNoteForPoint(LatLng point) {
    for (final entry in _exclusionRingNotes) {
      final ring = entry.key;
      if (ring.length >= 3 && _pointInPolygon(point, ring)) {
        final note = entry.value?.trim();
        if (note != null && note.isNotEmpty) {
          return note;
        }
        return null;
      }
    }
    return null;
  }

  bool _pointInPolygon(LatLng point, List<LatLng> polygon) {
    if (polygon.length < 3) return false;

    try {
      final closed = List<LatLng>.from(polygon);
      if (!_samePoint(closed.first, closed.last)) {
        closed.add(closed.first);
      }

      final ring = closed
          .map((p) => turf.Position.of([p.longitude, p.latitude]))
          .toList(growable: false);
      final geo = turf.Polygon(coordinates: [ring]);
      return turf.booleanPointInPolygon(
        turf.Position.of([point.longitude, point.latitude]),
        geo,
      );
    } catch (_) {
      return false;
    }
  }

  double _effectiveReachHeadingDegrees() {
    if (_isCompassAvailable && _compassHeadingDegrees != null) {
      return (_compassHeadingDegrees! + _manualHeadingOffsetDegrees + 360) %
          360;
    }
    return (_manualHeadingDegrees + 360) % 360;
  }

  void _nudgeReachHeading(double deltaDegrees) {
    setState(() {
      if (_isCompassAvailable && _compassHeadingDegrees != null) {
        _manualHeadingOffsetDegrees =
            (_manualHeadingOffsetDegrees + deltaDegrees + 360) % 360;
      } else {
        _manualHeadingDegrees =
            (_manualHeadingDegrees + deltaDegrees + 360) % 360;
      }
    });
  }

  String _headingDirectionLabel(double degrees) {
    final normalized = (degrees + 360) % 360;
    if (normalized >= 337.5 || normalized < 22.5) return 'N';
    if (normalized < 67.5) return 'NE';
    if (normalized < 112.5) return 'E';
    if (normalized < 157.5) return 'SE';
    if (normalized < 202.5) return 'S';
    if (normalized < 247.5) return 'SW';
    if (normalized < 292.5) return 'W';
    return 'NW';
  }

  ({List<LatLng> raw, List<LatLng> clipped}) _buildReachFan(
    LatLng center,
    double headingDegrees,
    double reachFeet,
  ) {
    const fanSpanDegrees = 180.0;
    const fanSteps = 18;

    final radiusMeters = reachFeet * 0.3048;
    final raw = <LatLng>[center];

    final halfSpan = fanSpanDegrees / 2;
    for (var i = 0; i <= fanSteps; i++) {
      final t = i / fanSteps;
      final bearing = (headingDegrees - halfSpan) + (fanSpanDegrees * t);
      raw.add(const Distance().offset(center, radiusMeters, bearing));
    }
    raw.add(center);

    final clipped = raw.where((p) {
      final insideOuter = _outerBoundaryRing.length < 3
          ? true
          : _pointInPolygon(p, _outerBoundaryRing);
      if (!insideOuter) return false;
      if (!_isInsideActiveSprayZone(p)) return false;

      for (final ring in _exclusionRings) {
        if (ring.length >= 3 && _pointInPolygon(p, ring)) {
          return false;
        }
      }
      return true;
    }).toList(growable: false);

    return (raw: raw, clipped: clipped);
  }

  List<List<LatLng>> _reachCoveragePolygons() {
    final polygons = <List<LatLng>>[];
    for (final sample in _reachSamples) {
      final fan = _buildReachFan(
        sample.point,
        sample.headingDegrees,
        sample.reachFeet,
      );
      if (fan.clipped.length >= 3) {
        polygons.add(fan.clipped);
      }
    }

    if (_latitude != 0 || _longitude != 0) {
      final liveFan = _buildReachFan(
        LatLng(_latitude, _longitude),
        _effectiveReachHeadingDegrees(),
        _swathWidthFeet,
      );
      if (liveFan.clipped.length >= 3) {
        polygons.add(liveFan.clipped);
      }
    }

    return polygons;
  }

  double _reachCoveredAreaSqMeters() {
    if (_reachSamples.isEmpty) return 0;

    var totalArea = 0.0;
    for (final sample in _reachSamples) {
      final fan = _buildReachFan(
        sample.point,
        sample.headingDegrees,
        sample.reachFeet,
      );
      final clippedRatio = fan.raw.isEmpty
          ? 0.0
          : (fan.clipped.length / fan.raw.length).clamp(0.0, 1.0);
      final radiusMeters = sample.reachFeet * 0.3048;
      final semiCircleArea = 0.5 * math.pi * radiusMeters * radiusMeters;
      totalArea += semiCircleArea * clippedRatio;
    }

    return totalArea;
  }

  List<_OverlapHeatCell> _buildOverlapHeatCells() {
    if (_paths.length < 3) return const [];
    if (_pathVersion == _heatCellsVersion &&
        _swathWidthFeet == _cachedSwathForHeat) {
      return _cachedHeatCells;
    }
    _heatCellsVersion = _pathVersion;
    _cachedSwathForHeat = _swathWidthFeet;

    final gridMeters = math.max(0.6, _swathWidthFeet * 0.3048 * 0.55);
    final cells = <String, _OverlapHeatCell>{};

    for (final point in _paths) {
      final latMeters = point.latitude * 111320.0;
      final lngMeters = point.longitude *
          math.max(1e-6, 111320.0 * math.cos(point.latitude * math.pi / 180));
      final x = (lngMeters / gridMeters).floor();
      final y = (latMeters / gridMeters).floor();
      final key = '$x:$y';

      final existing = cells[key];
      if (existing == null) {
        cells[key] = _OverlapHeatCell(
          center: LatLng(point.latitude, point.longitude),
          passes: 1,
        );
      } else {
        cells[key] = _OverlapHeatCell(
          center: existing.center,
          passes: existing.passes + 1,
        );
      }
    }

    final hotCells = cells.values.where((c) => c.passes > 1).toList();
    hotCells.sort((a, b) => b.passes.compareTo(a.passes));
    _cachedHeatCells = hotCells;
    return _cachedHeatCells;
  }

  double _distanceMiles() {
    if (_pathVersion == _distanceVersion) return _cachedDistanceMiles;
    _distanceVersion = _pathVersion;
    final mapService = context.read<MapService>();
    _cachedDistanceMiles = mapService.calculateDistanceMiles(_paths);
    return _cachedDistanceMiles;
  }

  double _liveCoveragePercent({bool fresh = false}) {
    if (_paths.length < 2) return 0;
    final estimate = _trueCoverage(fresh: fresh);
    if (estimate.targetAreaSqMeters <= 0) return 0;
    return estimate.coveragePercent;
  }

  /// Ground really covered so far, each spot counted once however many times
  /// it was passed, against the area being sprayed (the selected zone, every
  /// sprayable zone, the property boundary or the map view, minus exclusion
  /// zones). Pauses and GPS gaps are not counted as sprayed.
  CoverageEstimate _trueCoverage({bool fresh = false}) {
    final key = [
      _swathWidthFeet,
      _reachModeEnabled,
      _activeZoneSelection,
      identityHashCode(_specialZones),
      identityHashCode(_outerBoundaryRing),
      identityHashCode(_exclusionRings),
      _mapBounds?.north,
      _mapBounds?.south,
      _mapBounds?.east,
      _mapBounds?.west,
    ].join('|');
    final now = DateTime.now();
    final sameSetup = key == _coverageKey;
    if (sameSetup && _pathVersion == _coverageVersion) return _cachedCoverage;
    // While driving, the path grows every second; working it out every
    // couple of seconds is plenty and keeps the phone cool.
    if (!fresh &&
        sameSetup &&
        _isTracking &&
        now.difference(_coverageComputedAt) < const Duration(seconds: 2)) {
      return _cachedCoverage;
    }

    GeoPoint geo(LatLng p) => GeoPoint(p.latitude, p.longitude);
    List<GeoPoint> ring(List<LatLng> points) => points.map(geo).toList();

    final targets = <List<GeoPoint>>[];
    final activeZone = _activeSprayableZone();
    final sprayableZones = _sprayableZones();
    if (activeZone != null) {
      targets.add(ring(activeZone.ring));
    } else if (sprayableZones.isNotEmpty) {
      targets.addAll(sprayableZones.map((zone) => ring(zone.ring)));
    } else if (_outerBoundaryRing.length >= 3) {
      targets.add(ring(_outerBoundaryRing));
    } else if (_mapBounds != null) {
      final b = _mapBounds!;
      targets.add([
        GeoPoint(b.south, b.west),
        GeoPoint(b.south, b.east),
        GeoPoint(b.north, b.east),
        GeoPoint(b.north, b.west),
      ]);
    }

    final points = <GeoPoint>[];
    final gaps = <int>{};
    // Reach mode (hose or spot sprayer): the fan reached from each spot,
    // overlapping fans counted once.
    final fans = <List<GeoPoint>>[];
    if (_reachModeEnabled) {
      for (final sample in _reachSamples) {
        final fan = _buildReachFan(
          sample.point,
          sample.headingDegrees,
          sample.reachFeet,
        );
        fans.add(ring(fan.raw));
      }
    } else {
      for (var i = 0; i < _paths.length; i++) {
        final p = _paths[i];
        points.add(GeoPoint(p.latitude, p.longitude));
        if (p.segmentStart) gaps.add(i);
      }
    }

    _cachedCoverage = estimateCoverage(
      points: points,
      gapStarts: gaps,
      swathWidthMeters: _swathWidthFeet * 0.3048,
      sprayedRings: fans,
      targetRings: targets,
      excludedRings: _exclusionRings.map(ring).toList(),
    );
    _coverageKey = key;
    _coverageVersion = _pathVersion;
    _coverageComputedAt = now;
    return _cachedCoverage;
  }

  LatLng _initialCenter() {
    // Prefer current GPS position so tracking starts where the user actually
    // stands, not at the geometric centre of the property boundary.
    if (_latitude != 0 || _longitude != 0) {
      return LatLng(_latitude, _longitude);
    }

    if (_mapBounds != null) {
      return LatLng(
        (_mapBounds!.north + _mapBounds!.south) / 2,
        (_mapBounds!.east + _mapBounds!.west) / 2,
      );
    }

    return const LatLng(0, 0);
  }

  String _elapsedLabel() {
    return AppFormat.durationSeconds(_elapsedSeconds);
  }

  /// GPS signal quality colour used for the LIVE pill and accuracy label.
  ///   Green  ≤ 3 m — excellent
  ///   Light green ≤ 5 m — good
  ///   Amber  ≤ 8 m — acceptable (still recording)
  ///   Red    > 8 m — points being rejected
  Color _gpsSignalColor() {
    if (!_accuracy.isFinite || _accuracy <= 0) return Colors.green;
    if (_accuracy <= 3) return Colors.green;
    if (_accuracy <= 5) return Colors.lightGreen;
    if (_accuracy <= _maxAcceptedAccuracyMeters) return Colors.amber;
    return Colors.redAccent;
  }

  Widget _statChip({required String label, required String value}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.28),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withValues(alpha: 0.2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: Colors.white,
                  fontSize: 12,
                ),
          ),
          Text(
            value,
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                  fontSize: 16,
                ),
          ),
        ],
      ),
    );
  }

  // ── Compact Bottom Overlay ─────────────────────────────────────────────
  // LAYOUT CHANGE: The overlay is now ultra-compact so the map takes ≈75-80 %
  // of the screen. Only the essentials stay visible:
  //   • Status pill (LIVE / PAUSED + elapsed time)
  //   • Coverage % · Distance · Swath width (single info row)
  //   • Three action buttons: Pause, More ▾, Stop
  // Everything else (swath picker, undo, mark spot, stat details, product
  // status) lives in the "More ▾" bottom sheet.

  Widget _buildBottomOverlay() {
    final coverage = _liveCoveragePercent();
    final distance = _distanceMiles();
    final summary = _sessionSummary ?? _buildSessionSummary();
    final isCriticalProduct = _activeLowProductThreshold == 5;
    final isLowProduct = _activeLowProductThreshold == 10;

    return Container(
      margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.62),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Auto-pause banner (only shows when relevant)
          if (_autoPausedByInactivity && !_isTracking) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.orange.withValues(alpha: 0.6)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.pause_circle_outline, color: Colors.white, size: 18),
                  const SizedBox(width: 6),
                  const Expanded(
                    child: Text('Paused, no movement. Resume?',
                        style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13)),
                  ),
                  TextButton(onPressed: _togglePause, child: const Text('Resume')),
                ],
              ),
            ),
            const SizedBox(height: 6),
          ],
          // Critical product warning (shown inline only when low)
          if ((isLowProduct || isCriticalProduct) &&
              summary.tankCapacityGallons != null &&
              summary.estimatedProductUsed != null) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: isCriticalProduct
                    ? Colors.red.withValues(alpha: 0.20)
                    : Colors.orange.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(Icons.warning_amber,
                      color: isCriticalProduct ? Colors.red : Colors.orange, size: 16),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      '${(summary.remainingProduct ?? 0).clamp(0.0, summary.tankCapacityGallons ?? 0).toStringAsFixed(1)} gal left',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 12),
                    ),
                  ),
                  TextButton(
                    onPressed: (_isSessionEnded || _isSaving)
                        ? null
                        : _confirmFinishPartial,
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.orange,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                    ),
                    child: const Text('Finish as partial',
                        style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 4),
          ],
          // Weak GPS hint: fixes are arriving but too inaccurate to record.
          if (_gpsWeak && _isTracking && !_isSessionEnded) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.amber.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Row(
                children: [
                  Icon(Icons.gps_not_fixed, color: Colors.amber, size: 16),
                  SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      'GPS signal weak, points not being recorded',
                      style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 4),
          ],
          // ── Single-row info bar: status pill | GPS | coverage | distance | swath ──
          Row(
            children: [
              // Status pill — color reflects GPS signal quality when live.
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: _isTracking ? _gpsSignalColor() : Colors.orange,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  _isTracking ? 'LIVE ${_elapsedLabel()}' : 'PAUSED ${_elapsedLabel()}',
                  // Black reads better than white on every pill colour
                  // (green, light green, amber, orange, red) in the sun.
                  style: const TextStyle(
                      color: Colors.black, fontWeight: FontWeight.bold, fontSize: 13),
                ),
              ),
              if (_isTracking && _accuracy > 0) ...[
                const SizedBox(width: 4),
                Text(
                  '±${_accuracy.toStringAsFixed(0)}m',
                  style: TextStyle(
                    color: _gpsSignalColor(),
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
              ],
              const SizedBox(width: 8),
              // Coverage %: the number techs glance at most, so keep it big.
              Text(
                '${coverage.toStringAsFixed(0)}%',
                style: const TextStyle(
                    color: Colors.white, fontWeight: FontWeight.w800, fontSize: 20),
              ),
              const SizedBox(width: 6),
              Text(
                AppFormat.miles(distance),
                style: const TextStyle(
                    color: Colors.white, fontWeight: FontWeight.w600, fontSize: 14),
              ),
              const SizedBox(width: 6),
              // Spray width chip (tap opens More sheet). Shrinks with an
              // ellipsis on narrow phones instead of overflowing.
              Flexible(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: GestureDetector(
                    onTap: _isSessionEnded ? null : _showMoreSheet,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
                      ),
                      child: Text(
                        // "wide" only where there's room for it.
                        MediaQuery.sizeOf(context).width < 360
                            ? AppFormat.feet(_swathWidthFeet)
                            : '${AppFormat.feet(_swathWidthFeet)} wide',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // ── Action buttons: Pause | More ▾ | Stop ──
          // Three buttons give the operator everything needed at a glance.
          // "More ▾" opens a bottom sheet with swath picker, undo, mark spot,
          // and detailed stats — keeping the main overlay minimal.
          Row(
            children: [
              Expanded(
                flex: 3,
                child: ElevatedButton.icon(
                  onPressed: _isSessionEnded ? null : _togglePause,
                  icon: Icon(_isTracking ? Icons.pause : Icons.play_arrow, size: 22),
                  label: Text(_isTracking ? 'Pause' : 'Resume',
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green,
                    foregroundColor: Colors.white,
                    minimumSize: const Size(0, 52),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              // "More" — opens the detail bottom sheet
              Expanded(
                flex: 2,
                child: ElevatedButton.icon(
                  onPressed: _isSessionEnded ? null : _showMoreSheet,
                  icon: const Icon(Icons.expand_less, size: 20),
                  label: const Text('More',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF455A64),
                    foregroundColor: Colors.white,
                    minimumSize: const Size(0, 52),
                  ),
                ),
              ),
              // Wider gap so a gloved tap on More doesn't hit Stop.
              const SizedBox(width: 14),
              Expanded(
                flex: 2,
                child: ElevatedButton.icon(
                  onPressed: (_isSessionEnded || _isSaving)
                      ? null
                      : () => _confirmStopFromBack(fromStopButton: true),
                  icon: _isSaving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.stop_circle, size: 20),
                  label: Text(_isSaving ? 'Saving' : 'Stop',
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w700)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.red,
                    foregroundColor: Colors.white,
                    minimumSize: const Size(0, 52),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ── "More ▾" Bottom Sheet ──────────────────────────────────────────────
  // Contains everything removed from the main overlay to maximise map space:
  //   • Swath width segmented picker
  //   • Undo last 30 seconds
  //   • Mark Spot shortcut
  //   • Product status detail
  //   • Detailed stat chips (coverage, distance, accuracy, lat/lng)

  void _showMoreSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.grey[900],
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        // Wrap in StatefulBuilder so swath/spot changes update inside the sheet.
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final summary = _sessionSummary ?? _buildSessionSummary();
            final remainingPercent = _remainingProductPercent();
            final sizeLabel = _reachModeEnabled ? 'Spray reach' : 'Spray width';

            return Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Drag handle
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  // Swath width picker
                  Text('$sizeLabel: ${AppFormat.feet(_swathWidthFeet)}',
                      style: const TextStyle(
                          color: Colors.white, fontWeight: FontWeight.w600, fontSize: 14)),
                  const SizedBox(height: 6),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SegmentedButton<String>(
                      showSelectedIcon: false,
                      multiSelectionEnabled: false,
                      selected: <String>{_swathSegmentSelection},
                      segments: [
                        ..._presetSwathFeet.map(
                          (feet) => ButtonSegment<String>(
                            value: feet.toStringAsFixed(1),
                            label: Text('${feet.toStringAsFixed(1)} ft'),
                          ),
                        ),
                        const ButtonSegment<String>(value: 'custom', label: Text('Custom')),
                      ],
                      onSelectionChanged: _isSessionEnded
                          ? null
                          : (selected) async {
                              final value = selected.first;
                              if (value == 'custom') {
                                await _openCustomSwathPicker();
                                setSheetState(() {});
                                setState(() {});
                                return;
                              }
                              final parsed = double.tryParse(value);
                              if (parsed == null) return;
                              _setSwathWidthFeet(parsed);
                              setSheetState(() {});
                            },
                    ),
                  ),
                  if (_isCustomSwathSelection)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        'Custom: ${_swathWidthFeet.toStringAsFixed(1)} ft',
                        style: const TextStyle(color: Colors.white70, fontSize: 12),
                      ),
                    ),
                  const SizedBox(height: 14),
                  // Quick-action buttons row
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _isSessionEnded
                              ? null
                              : () {
                                  _undoLast30Seconds();
                                  Navigator.pop(ctx);
                                },
                          icon: const Icon(Icons.undo_outlined, size: 18),
                          label: const Text('Undo 30s'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: const BorderSide(color: Colors.white38),
                            minimumSize: const Size(0, 48),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: (_isSessionEnded || !_spotTreatmentMode)
                              ? null
                              : () {
                                  _markSpot();
                                  Navigator.pop(ctx);
                                },
                          icon: const Icon(Icons.add_location_alt_outlined, size: 18),
                          label: const Text('Mark spot'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: const BorderSide(color: Colors.white38),
                            minimumSize: const Size(0, 48),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  // Product status (full detail)
                  if (summary.tankCapacityGallons != null &&
                      summary.estimatedProductUsed != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Text(
                        '${summary.estimatedProductUsed!.toStringAsFixed(1)} ${summary.applicationRateUnit} used · '
                        '${(summary.remainingProduct ?? 0).clamp(0.0, summary.tankCapacityGallons ?? 0).toStringAsFixed(1)} gal left'
                        '${remainingPercent != null ? ' (${remainingPercent.toStringAsFixed(0)}%)' : ''}',
                        style: const TextStyle(color: Colors.white70, fontSize: 13),
                      ),
                    ),
                  // Detailed stat chips
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _statChip(label: 'Coverage', value: AppFormat.percent(_liveCoveragePercent())),
                      _statChip(label: 'Distance', value: AppFormat.miles(_distanceMiles())),
                      _statChip(label: 'GPS accuracy', value: AppFormat.meters(_accuracy)),
                      _statChip(label: 'Location', value: AppFormat.latLng(_latitude, _longitude)),
                    ],
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }


  Widget _buildCancelJobButton() {
    return FloatingActionButton.extended(
      heroTag: 'cancel_job_btn',
      onPressed: (_isSessionEnded || _isSaving) ? null : _onCancelJobPressed,
      backgroundColor: const Color(0xCCD32F2F),
      foregroundColor: Colors.white,
      icon: const Icon(Icons.cancel_outlined),
      label: const Text('Cancel job'),
    );
  }

  // ── Advanced Drawer ───────────────────────────────────────────────────────

  Widget _buildAdvancedDrawer(BuildContext context) {
    return Drawer(
      backgroundColor: Colors.black.withOpacity(0.96),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(left: Radius.circular(20)),
      ),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Text(
                    'Advanced Controls',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
                const SizedBox(height: 18),
                if (_sprayableZones().isNotEmpty) ...[
                  DropdownButtonFormField<String>(
                    value: _activeZoneSelection,
                    isExpanded: true,
                    dropdownColor: Colors.black.withValues(alpha: 0.92),
                    style: const TextStyle(color: Colors.white),
                    iconEnabledColor: Colors.white,
                    decoration: InputDecoration(
                      labelText: 'Spray zone',
                      labelStyle: const TextStyle(color: Colors.white70),
                      enabledBorder: OutlineInputBorder(
                        borderSide: BorderSide(
                          color: Colors.white.withValues(alpha: 0.3),
                        ),
                      ),
                      focusedBorder: const OutlineInputBorder(
                        borderSide: BorderSide(color: Colors.white),
                      ),
                    ),
                    items: [
                      const DropdownMenuItem<String>(
                        value: _allSprayableSelectionId,
                        child: Text('All spray zones'),
                      ),
                      ..._sprayableZones().map(
                        (zone) => DropdownMenuItem<String>(
                          value: zone.id,
                          child: Text(
                            'Spraying ${zone.name}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                    onChanged: _isSessionEnded
                        ? null
                        : (value) {
                            if (value == null) return;
                            setState(() => _activeZoneSelection = value);
                          },
                  ),
                  const SizedBox(height: 18),
                ],
                _drawerSwitch(
                  title: 'Side spray',
                  trailing: _helpIcon('Side spray',
                      'Counts spray off to one side instead of all around you. '
                      'Use it with a hose or spot sprayer along edges, bushes and fences. '
                      'The direction follows your compass, or turn it with the arrows.'),
                  subtitle: _reachModeEnabled
                      ? 'Facing ${_headingDirectionLabel(_effectiveReachHeadingDegrees())}'
                      : 'Off: counts spray all around you',
                  value: _reachModeEnabled,
                  onChanged: _isSessionEnded ? null : _setReachModeEnabled,
                ),
                if (_reachModeEnabled)
                  Row(
                    children: [
                      IconButton(
                        onPressed: () => _nudgeReachHeading(-15),
                        tooltip: 'Turn left',
                        icon: const Icon(Icons.rotate_left),
                        color: Colors.white,
                      ),
                      Expanded(
                        child: Text(
                          _isCompassAvailable
                              ? 'Compass: ${_headingDirectionLabel(_effectiveReachHeadingDegrees())}'
                              : 'Set by hand: ${_headingDirectionLabel(_effectiveReachHeadingDegrees())}',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ),
                      IconButton(
                        onPressed: () => _nudgeReachHeading(15),
                        tooltip: 'Turn right',
                        icon: const Icon(Icons.rotate_right),
                        color: Colors.white,
                      ),
                    ],
                  ),
                const Divider(color: Colors.white24, height: 24),
                _drawerSwitch(
                  title: 'Overlap Heatmap',
                  trailing: _helpIcon('Overlap Heatmap',
                      'Highlights areas you\'ve crossed more than once in red/yellow. '
                      'Helps you see where you\'re wasting product with excessive overlap.'),
                  subtitle: 'Highlights multi-pass zones in red',
                  value: _showOverlapHeatmap,
                  onChanged: _isSessionEnded
                      ? null
                      : (v) => setState(() => _showOverlapHeatmap = v),
                ),
                const Divider(color: Colors.white24, height: 24),
                // Blackout Mode toggle — turns the display almost entirely black
                // to save battery (especially on OLED) and reduce glare in the
                // field. Tracking & GPS continue running in the foreground.
                // NOTE: On PWAs this is cosmetic — the browser still controls
                // the backlight, but minimising rendered pixels still helps.
                _drawerSwitch(
                  title: 'Blackout Mode',
                  trailing: _helpIcon('Blackout Mode',
                      'Blacks out the screen to save battery (especially on OLED). '
                      'GPS tracking continues. Tap Restore View to go back. '
                      'On PWAs the OS still controls backlight, but it reduces glare.'),
                  subtitle: _blackoutMode
                      ? 'Screen dimmed. Tap Restore View to exit'
                      : 'Dim screen to save battery in the field',
                  value: _blackoutMode,
                  onChanged: _isSessionEnded
                      ? null
                      : (v) {
                          setState(() => _blackoutMode = v);
                          // Close the drawer so the blackout overlay is visible.
                          if (v) Navigator.of(context).pop();
                        },
                ),
                const Divider(color: Colors.white24, height: 24),
                _drawerSwitch(
                  title: 'Spot Treatment',
                  trailing: _helpIcon('Spot Treatment Mode',
                      'Tap to mark individual problem spots (ant hills, weed patches, etc.) '
                      'on the map. Adjust the radius to match the treatment area.'),
                  subtitle: _spotTreatmentMode
                      ? '${_spotTreatments.length} spot${_spotTreatments.length != 1 ? 's' : ''} marked'
                      : 'Mark individual treatment spots',
                  value: _spotTreatmentMode,
                  onChanged: _isSessionEnded
                      ? null
                      : (v) => setState(() => _spotTreatmentMode = v),
                ),
                if (_spotTreatmentMode) ...[
                  const SizedBox(height: 6),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: _isSessionEnded ? null : _markSpot,
                      icon: const Icon(Icons.add_location_alt_outlined),
                      label: Text(
                        'Mark spot  ·  ${_spotRadiusFeet.toStringAsFixed(0)} ft',
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF6A1B9A),
                        foregroundColor: Colors.white,
                        minimumSize: const Size.fromHeight(48),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      Text('1 ft',
                          style: Theme.of(context)
                              .textTheme
                              .labelSmall
                              ?.copyWith(color: Colors.white70)),
                      Expanded(
                        child: Slider(
                          value: _spotRadiusFeet,
                          min: 1.0,
                          max: 10.0,
                          divisions: 9,
                          label: '${_spotRadiusFeet.toStringAsFixed(0)} ft',
                          activeColor: const Color(0xFF6A1B9A),
                          onChanged: _isSessionEnded
                              ? null
                              : (v) => setState(() => _spotRadiusFeet = v),
                        ),
                      ),
                      Text('10 ft',
                          style: Theme.of(context)
                              .textTheme
                              .labelSmall
                              ?.copyWith(color: Colors.white70)),
                    ],
                  ),
                ],
                const Divider(color: Colors.white24, height: 24),
                _drawerSwitch(
                  title: 'High-Precision GPS',
                  trailing: _helpIcon('High-Precision GPS',
                      'Uses raw GNSS measurements or high-frequency sampling for better accuracy. '
                      'Drains battery faster. Only available on supported Android devices.'),
                  subtitle: _isCheckingGnssSupport
                      ? 'Checking...'
                      : _isRawGnssSupported
                          ? 'Raw GNSS available'
                          : _canUseHighPrecisionMode
                              ? 'High-frequency GPS'
                              : 'Unsupported',
                  value: _highAccuracyGnssEnabled,
                  onChanged: (!_canUseHighPrecisionMode || _isSessionEnded)
                      ? null
                      : (v) => _setHighAccuracyGnssEnabled(v),
                ),
                const SizedBox(height: 24),
                // Stats
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _statChip(label: 'Location', value: AppFormat.latLng(_latitude, _longitude)),
                    _statChip(label: 'GPS accuracy', value: AppFormat.meters(_accuracy)),
                    _statChip(label: 'Distance', value: AppFormat.miles(_distanceMiles())),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── Help icon for advanced drawer toggles ──────────────────────────────
  // Tapping the "?" shows a short explanation dialog so the operator
  // understands what each toggle does without leaving the drawer.

  Widget _helpIcon(String title, String explanation) {
    return GestureDetector(
      onTap: () {
        showDialog<void>(
          context: context,
          builder: (_) => AlertDialog(
            title: Text(title),
            content: Text(explanation),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Got it'),
              ),
            ],
          ),
        );
      },
      // Padding makes a gloved-finger-size tap area around the small icon.
      behavior: HitTestBehavior.opaque,
      child: const Padding(
        padding: EdgeInsets.all(12),
        child: Icon(Icons.help_outline, color: Colors.white70, size: 20),
      ),
    );
  }

  Widget _drawerSwitch({
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool>? onChanged,
    Widget? trailing,
  }) {
    return SwitchListTile.adaptive(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              title,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ),
          if (trailing != null) trailing,
        ],
      ),
      subtitle: Text(
        subtitle,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: Colors.white70,
            ),
      ),
      value: value,
      onChanged: onChanged,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // Always release wakelock on dispose — covers cases where the widget is
    // removed without going through the normal stop/abandon flow (e.g. OS kill).
    unawaited(_disablePersistentWakelock());
    _positionStream?.cancel();
    _connectivitySubscription?.cancel();
    _rawGnssSubscription?.cancel();
    _magnetometerStream?.cancel();
    _elapsedTimer?.cancel();
    _wakeLockRefreshTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final interactionFlags = _orientationLocked
        ? (InteractiveFlag.all & ~InteractiveFlag.rotate)
        : InteractiveFlag.all;

    // Back mid-job asks first instead of silently dropping the job.
    return PopScope<Object?>(
      canPop: _isSessionEnded && !_isSaving,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) return;
        // Back with the side panel open just closes the panel.
        final scaffold = _scaffoldKey.currentState;
        if (scaffold != null && scaffold.isEndDrawerOpen) {
          scaffold.closeEndDrawer();
          return;
        }
        unawaited(_confirmStopFromBack());
      },
      child: Scaffold(
      key: _scaffoldKey,
      extendBodyBehindAppBar: true,
      endDrawer: _buildAdvancedDrawer(context),
      appBar: AppBar(
        backgroundColor: Colors.black.withValues(alpha: 0.26),
        title: Text(
          widget.propertyName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
        ),
        actions: [
          Builder(
            builder: (ctx) => IconButton(
              icon: const Icon(Icons.more_vert, color: Colors.white),
              tooltip: 'More',
              onPressed: () => Scaffold.of(ctx).openEndDrawer(),
            ),
          ),
        ],
      ),
      body: _isLoadingMap
          ? const Center(child: CircularProgressIndicator())
          : Stack(
              children: [
                Positioned.fill(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 220),
                    switchInCurve: Curves.easeOut,
                    switchOutCurve: Curves.easeIn,
                    child: FlutterMap(
                      key: const ValueKey('tracking_map'),
                      mapController: _mapController,
                      options: MapOptions(
                        initialCenter: _initialCenter(),
                        initialZoom: _mapBounds != null ? 18 : 16,
                        interactionOptions:
                            InteractionOptions(flags: interactionFlags),
                      ),
                      children: [
                        TileLayer(
                          urlTemplate: _property?.hasOrthomosaic() == true
                              ? 'https://{s}.tile.openstreetmap.org/{z}/{x}/{y}.png'
                              : MapTileDefaults.satellite(_satelliteUrlTemplate),
                          subdomains: _property?.hasOrthomosaic() == true
                              ? const ['a', 'b', 'c']
                              : const [],
                          userAgentPackageName: MapTileDefaults.userAgent,
                          errorImage: MapTileDefaults.offlineTileImage,
                          evictErrorTileStrategy:
                              EvictErrorTileStrategy.notVisibleRespectMargin,
                        ),
                        if (_orthomosaicDisplayUrl != null &&
                            _mapBounds != null)
                          OverlayImageLayer(
                            overlayImages: [
                              OverlayImage(
                                bounds: _mapBounds!,
                                opacity: 0.9,
                                imageProvider:
                                    NetworkImage(_orthomosaicDisplayUrl!),
                              ),
                            ],
                          ),
                        if (_propertyBoundary.length >= 3)
                          PolygonLayer(
                            polygons: [
                              Polygon(
                                points: _propertyBoundary,
                                borderColor: Colors.blue,
                                borderStrokeWidth: 2,
                                color: Colors.blue.withValues(alpha: 0.08),
                                isFilled: true,
                              ),
                            ],
                          ),
                        if (_outerBoundaryDashed.isNotEmpty)
                          PolylineLayer(polylines: _outerBoundaryDashed),
                        if (_specialZones.isNotEmpty)
                          PolygonLayer(
                            polygons: _specialZones
                                .map(
                                  (zone) => Polygon(
                                    points: zone.ring,
                                    color: zone.color.withValues(alpha: 0.22),
                                    borderColor: zone.color,
                                    borderStrokeWidth: 1.4,
                                    isFilled: true,
                                  ),
                                )
                                .toList(growable: false),
                          ),
                        if (_exclusionPolygons.isNotEmpty)
                          PolygonLayer(polygons: _exclusionPolygons),
                        if ((_reachModeEnabled && _reachCoveragePolygons().isNotEmpty) || (!_reachModeEnabled && _paths.length >= 2))
                          PolylineLayer(
                            polylines: [
                              // Douglas-Peucker smoothed so curves look clean;
                              // the full _paths list is still used for the
                              // coverage numbers.
                              for (final segment in _smoothedRenderPath())
                                if (segment.length >= 2)
                                  Polyline(
                                    points: segment,
                                    strokeWidth: 4,
                                    color: Colors.green,
                                  ),
                            ],
                          ),
                        if (_showOverlapHeatmap)
                          Builder(
                            builder: (context) {
                              final heatCells = _buildOverlapHeatCells();
                              if (heatCells.isEmpty) {
                                return const SizedBox.shrink();
                              }

                              final maxPasses = heatCells
                                  .map((cell) => cell.passes)
                                  .reduce(math.max)
                                  .toDouble();
                              // Meters: half the swath width (feet to m).
                              final radius = math.max(
                                  0.5, _swathWidthFeet * 0.3048 / 2);

                              return CircleLayer(
                                circles: heatCells.map((cell) {
                                  final intensity = (cell.passes / maxPasses)
                                      .clamp(0.15, 1.0);
                                  final alpha = 0.14 + (0.42 * intensity);
                                  return CircleMarker(
                                    point: cell.center,
                                    radius: radius,
                                    color: Color.lerp(
                                      const Color(0xFFFFEE58),
                                      const Color(0xFFD50000),
                                      intensity,
                                    )!
                                        .withValues(alpha: alpha),
                                    borderColor:
                                        Colors.red.withValues(alpha: 0.28),
                                    borderStrokeWidth: 1,
                                    useRadiusInMeter: true,
                                  );
                                }).toList(growable: false),
                              );
                            },
                          ),
                        if ((_reachModeEnabled && _reachCoveragePolygons().isNotEmpty) || (!_reachModeEnabled && _paths.length >= 2))
                          Builder(
                            builder: (context) {
                              if (!_reachModeEnabled) {
                                // The sprayed band: one swath-wide stroke
                                // along each stretch of driving, sized in
                                // meters so it matches the ground at any zoom.
                                return PolylineLayer(
                                  polylines: [
                                    for (final segment
                                        in _smoothedRenderPath())
                                      if (segment.length >= 2)
                                        Polyline(
                                          points: segment,
                                          strokeWidth: math.max(
                                              0.3, _swathWidthFeet * 0.3048),
                                          useStrokeWidthInMeter: true,
                                          color: Colors.green
                                              .withValues(alpha: 0.22),
                                        ),
                                  ],
                                );
                              }
                              final reachPolygons = _reachCoveragePolygons();
                              if (reachPolygons.isEmpty) {
                                return const SizedBox.shrink();
                              }
                              return PolygonLayer(
                                polygons: reachPolygons
                                    .where((ring) => ring.length >= 3)
                                    .map(
                                      (ring) => Polygon(
                                        points: ring,
                                        color: Colors.green
                                            .withValues(alpha: 0.22),
                                        borderColor: Colors.green,
                                        borderStrokeWidth: 1.4,
                                        isFilled: true,
                                      ),
                                    )
                                    .toList(growable: false),
                              ).animate().fadeIn(
                                    duration: 280.ms,
                                    curve: Curves.easeOut,
                                  );
                            },
                          ),
                        if (_latitude != 0 || _longitude != 0)
                          MarkerLayer(
                            markers: [
                              Marker(
                                point: LatLng(_latitude, _longitude),
                                width: 24,
                                height: 24,
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF00C853),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: Colors.white,
                                      width: 2,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        // Spot treatment circles
                        if (_spotTreatments.isNotEmpty)
                          CircleLayer(
                            circles: _spotTreatments
                                .map(
                                  (spot) => CircleMarker(
                                    point: spot.center,
                                    radius: spot.radiusFeet * 0.3048,
                                    color: const Color(0xFF6A1B9A)
                                        .withValues(alpha: 0.28),
                                    borderColor: const Color(0xFF6A1B9A),
                                    borderStrokeWidth: 2,
                                    useRadiusInMeter: true,
                                  ),
                                )
                                .toList(growable: false),
                          ),
                        // POI markers
                        if (_poiMarkers.isNotEmpty)
                          MarkerLayer(
                            markers: _poiMarkers
                                .map(
                                  (poi) => Marker(
                                    point: poi.point,
                                    width: 52,
                                    height: 52,
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.all(5),
                                          decoration: BoxDecoration(
                                            color: const Color(0xFFFF8F00),
                                            shape: BoxShape.circle,
                                            border: Border.all(
                                              color: Colors.white,
                                              width: 1.5,
                                            ),
                                          ),
                                          child: Icon(poi.icon,
                                              size: 14,
                                              color: Colors.white),
                                        ),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 4, vertical: 1),
                                          decoration: BoxDecoration(
                                            color: Colors.black
                                                .withValues(alpha: 0.65),
                                            borderRadius:
                                                BorderRadius.circular(4),
                                          ),
                                          child: Text(
                                            poi.label,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 8,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                )
                                .toList(growable: false),
                          ),
                      ],
                    ),
                  ),
                ),
                Positioned(
                  left: 14,
                  // Compact overlay is ~120 px tall; keep cancel button above it.
                  bottom: MediaQuery.of(context).padding.bottom + 140,
                  child: Opacity(
                    opacity: 0.86,
                    child: _buildCancelJobButton(),
                  ),
                ),
                Positioned(
                  right: 16,
                  top: MediaQuery.of(context).padding.top + 64,
                  child: FloatingActionButton.small(
                    heroTag: 'orientation_lock_btn',
                    tooltip: _orientationLocked
                        ? 'Let the map turn'
                        : 'Stop the map turning',
                    onPressed: () {
                      setState(() => _orientationLocked = !_orientationLocked);
                    },
                    backgroundColor: _orientationLocked
                        ? const Color(0xCC1565C0)
                        : Colors.black.withValues(alpha: 0.55),
                    foregroundColor: Colors.white,
                    child: Icon(
                      _orientationLocked
                          ? Icons.explore_off_outlined
                          : Icons.explore,
                    ),
                  ),
                ),
                // POI quick-mark button
                Positioned(
                  right: 16,
                  top: MediaQuery.of(context).padding.top + 116,
                  child: FloatingActionButton.small(
                    heroTag: 'poi_btn',
                    onPressed: _isSessionEnded ? null : _showPoiPicker,
                    backgroundColor: const Color(0xCCFF8F00),
                    foregroundColor: Colors.white,
                    tooltip: "Note what's here",
                    child: const Icon(Icons.place_outlined),
                  ),
                ),
                Positioned(
                  right: 16,
                  top: MediaQuery.of(context).padding.top + 168,
                  child: FloatingActionButton.small(
                    heroTag: 'blackout_btn',
                    onPressed: _isSessionEnded
                        ? null
                        : () => setState(() => _blackoutMode = !_blackoutMode),
                    backgroundColor: _blackoutMode
                        ? const Color(0xCCFB8C00)
                        : Colors.black.withValues(alpha: 0.55),
                    foregroundColor: Colors.white,
                    tooltip: _blackoutMode ? 'Restore View' : 'Blackout Mode',
                    child: Icon(
                      _blackoutMode
                          ? Icons.visibility
                          : Icons.visibility_off_outlined,
                    ),
                  ),
                ),
                Align(
                  alignment: Alignment.bottomCenter,
                  child: _buildBottomOverlay(),
                ),
                // ── Blackout Mode overlay ──────────────────────────────────
                // Covers the entire screen with near-black when active.
                // GPS tracking, timers, and point collection continue normally
                // because only the visual layer is hidden — no state changes.
                // On PWAs the OS still drives the display backlight, but
                // blacking out rendered pixels reduces OLED power draw and
                // eliminates glare. Combine with "Keep Screen Always On" so
                // the wakelock holds the screen active while Blackout dims it.
                if (_blackoutMode)
                  Positioned.fill(
                    child: GestureDetector(
                      // Absorb all taps so the map & controls behind can't be
                      // accidentally activated through gloves or pocket presses.
                      onTap: () {},
                      child: Container(
                        color: const Color(0xFA000000), // 98 % opaque black
                        child: SafeArea(
                          child: Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                // Pulsing status indicator so the user knows
                                // tracking is still alive.
                                Icon(
                                  _isTracking
                                      ? Icons.gps_fixed
                                      : Icons.pause_circle_outline,
                                  color: _isTracking
                                      ? const Color(0xFF00E676)
                                      : Colors.orange,
                                  size: 36,
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  _isTracking
                                      ? 'Tracking · ${_elapsedLabel()}'
                                      : 'Paused',
                                  style: const TextStyle(
                                    color: Colors.white54,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 32),
                                // "Restore View" button — large enough for
                                // gloved taps (72 × 72 hit area) but requires
                                // a deliberate press so it won't fire from an
                                // accidental pocket brush.
                                SizedBox(
                                  width: 180,
                                  height: 56,
                                  child: ElevatedButton.icon(
                                    onPressed: () =>
                                        setState(() => _blackoutMode = false),
                                    icon: const Icon(Icons.visibility),
                                    label: const Text('Restore View'),
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: const Color(0xFFFF8F00),
                                      foregroundColor: Colors.white,
                                      textStyle: const TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w700,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius:
                                            BorderRadius.circular(28),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (_locationIssue != null && !_isSessionEnded)
                  Positioned.fill(child: _buildLocationIssueCard()),
              ],
            ),
      ),
    );
  }

  Future<void> _openLocationSettingsForIssue() async {
    try {
      if (_locationIssue == _LocationIssue.servicesOff) {
        await Geolocator.openLocationSettings();
      } else {
        await Geolocator.openAppSettings();
      }
    } catch (_) {
      if (!mounted) return;
      _showSnackBar(
        AppSnackBar.warning(
          'Could not open settings. Please turn on location for CoverTrack in your device settings.',
        ),
      );
    }
  }

  /// Blocking card shown when location is off or not allowed, with a way to
  /// fix it. Tracking resumes on "Try again" or when the app comes back.
  Widget _buildLocationIssueCard() {
    final issue = _locationIssue;
    var title = 'Location access needed';
    var message =
        'CoverTrack needs permission to use your location to record your '
        'path. Tap Try again to allow it, or open settings.';
    if (issue == _LocationIssue.servicesOff) {
      title = 'Location is turned off';
      message =
          'CoverTrack needs location to record your path. Turn on location '
          'in your device settings, then tap Try again.';
    } else if (issue == _LocationIssue.permissionBlocked) {
      title = 'Location access is blocked';
      message =
          'CoverTrack is not allowed to use your location. Open settings, '
          'allow location for CoverTrack, then tap Try again.';
    }

    return ColoredBox(
      color: Colors.black.withValues(alpha: 0.72),
      child: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.location_off, size: 36),
                    const SizedBox(height: 12),
                    Text(
                      title,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                    const SizedBox(height: 8),
                    Text(message),
                    const SizedBox(height: 4),
                    Text(
                      'Your job is paused until location works again.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(
                          onPressed: _openLocationSettingsForIssue,
                          child: const Text('Open settings'),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          onPressed: () => unawaited(_startTracking()),
                          child: const Text('Try again'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SpecialZoneOverlay {
  const _SpecialZoneOverlay({
    required this.id,
    required this.name,
    required this.type,
    required this.color,
    required this.isSprayable,
    required this.ring,
  });

  final String id;
  final String name;
  final String type;
  final Color color;
  final bool isSprayable;
  final List<LatLng> ring;
}

class _SessionSummary {
  const _SessionSummary({
    required this.overlapPercent,
    required this.overlapThreshold,
    required this.applicationRateUnit,
    this.overlapSavingsEstimate,
    this.tankCapacityGallons,
    this.estimatedProductUsed,
    this.remainingProduct,
    this.partialCompletionReason,
    this.checklistData,
  });

  final double overlapPercent;
  final double overlapThreshold;
  final double? overlapSavingsEstimate;
  final double? tankCapacityGallons;
  final double? estimatedProductUsed;
  final double? remainingProduct;
  final String applicationRateUnit;
  final String? partialCompletionReason;
  final Map<String, dynamic>? checklistData;

  Map<String, dynamic> toSessionExtraData() {
    return {
      'overlap_percent': overlapPercent,
      'overlap_savings_estimate': overlapSavingsEstimate,
      'overlap_threshold': overlapThreshold,
      'tank_capacity_gallons': tankCapacityGallons,
      'application_rate_unit': applicationRateUnit,
      'partial_completion_reason': partialCompletionReason,
      'checklist_data': checklistData,
    };
  }

  _SessionSummary copyWith({
    Map<String, dynamic>? checklistData,
  }) {
    return _SessionSummary(
      overlapPercent: overlapPercent,
      overlapThreshold: overlapThreshold,
      overlapSavingsEstimate: overlapSavingsEstimate,
      tankCapacityGallons: tankCapacityGallons,
      estimatedProductUsed: estimatedProductUsed,
      remainingProduct: remainingProduct,
      applicationRateUnit: applicationRateUnit,
      partialCompletionReason: partialCompletionReason,
      checklistData: checklistData ?? this.checklistData,
    );
  }
}

class _ReachSpraySample {
  const _ReachSpraySample({
    required this.point,
    required this.headingDegrees,
    required this.reachFeet,
    required this.timestamp,
  });

  final LatLng point;
  final double headingDegrees;
  final double reachFeet;
  final DateTime timestamp;
}

class _OverlapHeatCell {
  const _OverlapHeatCell({
    required this.center,
    required this.passes,
  });

  final LatLng center;
  final int passes;
}

// ── Spot treatment data ───────────────────────────────────────────────────────

class _SpotTreatment {
  const _SpotTreatment({
    required this.center,
    required this.radiusFeet,
    required this.label,
  });

  final LatLng center;
  final double radiusFeet;
  final String label;
}

// ── Point-of-interest data ────────────────────────────────────────────────────

class _PoiMarker {
  const _PoiMarker({
    required this.point,
    required this.label,
    required this.icon,
  });

  final LatLng point;
  final String label;
  final IconData icon;
}

// ── POI preset chip widget ────────────────────────────────────────────────────

class _PoiPresetChip extends StatelessWidget {
  const _PoiPresetChip({
    required this.label,
    required this.icon,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        foregroundColor: Colors.white,
        side: BorderSide(color: Colors.white.withOpacity(0.4)),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      ),
      onPressed: onTap,
      icon: Icon(icon, size: 18),
      label: Text(label),
    );
  }
}














