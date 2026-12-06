import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'demo_fields.dart';

/// Where the demo gets GPS fixes from.
enum DemoGpsMode {
  /// A sped-up walk around the job's field, so a desktop visitor sees the
  /// map fill in without moving.
  simulated,

  /// The browser's real location, for a visitor walking with a phone.
  real,
}

/// Stands in for the platform location plugin in the web demo.
///
/// The app keeps calling `Geolocator` as it always does. This decides
/// whether those calls get the visitor's real position or a simulated walk
/// around the field of the job in progress.
class DemoLocationPlatform extends GeolocatorPlatform {
  DemoLocationPlatform({
    required GeolocatorPlatform real,
    required DemoField homeField,
    required this.realLocationAllowed,
    required this.userId,
  })  : _real = real,
        _homeField = homeField {
    _field = homeField;
    _plan = null;
  }

  final GeolocatorPlatform _real;
  final DemoField _homeField;
  final String userId;

  /// Whether the browser gave us the visitor's location at start-up.
  final bool realLocationAllowed;

  /// Walking speed of the simulation, about three times a brisk walk.
  static const double simulatedSpeedMps = 8.0;
  static const Duration _tick = Duration(milliseconds: 300);

  final ValueNotifier<DemoGpsMode> mode =
      ValueNotifier<DemoGpsMode>(DemoGpsMode.simulated);

  late DemoField _field;
  SprayJobPlan? _plan;
  double _swathFeet = 10;
  double _cursorMeters = 0;
  int _listeners = 0;
  Timer? _timer;
  final List<StreamController<Position>> _controllers = [];

  bool get _simulated => mode.value == DemoGpsMode.simulated;

  /// Called when a job starts, so the simulated walk covers that job's
  /// field. Falls back to the visitor's demo yard.
  void startJobOn(DemoField? field) {
    _field = field ?? _homeField;
    _plan = null;
    _cursorMeters = 0;
  }

  Future<SprayJobPlan> _ensurePlan() async {
    final swath = await _readSwathFeet();
    if (_plan == null || (swath - _swathFeet).abs() > 1e-6) {
      _swathFeet = swath;
      _plan = SprayJobPlan.build(_field, swathFeet: _swathFeet);
    }
    return _plan!;
  }

  Future<double> _readSwathFeet() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getDouble('tracking_swath_width_feet_$userId') ?? 10;
    } catch (_) {
      return 10;
    }
  }

  TrackPoint _pointAt(SprayJobPlan plan, double meters) {
    if (plan.points.isEmpty) {
      return TrackPoint(_field.center, true, 0);
    }
    final perPoint = plan.lengthMeters / plan.points.length;
    final index = (meters / (perPoint <= 0 ? 1 : perPoint))
        .floor()
        .clamp(0, plan.points.length - 1);
    return plan.points[index];
  }

  Position _toPosition(LatLng p, {required bool moving}) => Position(
        latitude: p.latitude,
        longitude: p.longitude,
        timestamp: DateTime.now(),
        accuracy: 2.0,
        altitude: 0,
        altitudeAccuracy: 3,
        heading: 0,
        headingAccuracy: 10,
        speed: moving ? simulatedSpeedMps : 0,
        speedAccuracy: 0.5,
        isMocked: true,
      );

  void _onTick() async {
    if (_listeners == 0) return;
    final plan = await _ensurePlan();
    final atEnd = _cursorMeters >= plan.lengthMeters;
    if (!atEnd) {
      _cursorMeters += simulatedSpeedMps * _tick.inMilliseconds / 1000;
    }
    final pos = _toPosition(
      _pointAt(plan, _cursorMeters).position,
      moving: !atEnd,
    );
    for (final c in List.of(_controllers)) {
      if (!c.isClosed) c.add(pos);
    }
  }

  // ------------------------------------------------------------------
  // GeolocatorPlatform
  // ------------------------------------------------------------------

  @override
  Future<LocationPermission> checkPermission() => _simulated
      ? Future.value(LocationPermission.whileInUse)
      : _real.checkPermission();

  @override
  Future<LocationPermission> requestPermission() => _simulated
      ? Future.value(LocationPermission.whileInUse)
      : _real.requestPermission();

  @override
  Future<bool> isLocationServiceEnabled() =>
      _simulated ? Future.value(true) : _real.isLocationServiceEnabled();

  @override
  Future<Position?> getLastKnownPosition({
    bool forceLocationManager = false,
  }) async {
    if (!_simulated) {
      return _real.getLastKnownPosition(
          forceLocationManager: forceLocationManager);
    }
    final plan = await _ensurePlan();
    return _toPosition(_pointAt(plan, _cursorMeters).position, moving: false);
  }

  @override
  Future<Position> getCurrentPosition({
    LocationSettings? locationSettings,
  }) async {
    if (!_simulated) {
      return _real.getCurrentPosition(locationSettings: locationSettings);
    }
    final plan = await _ensurePlan();
    return _toPosition(_pointAt(plan, _cursorMeters).position, moving: false);
  }

  @override
  Stream<Position> getPositionStream({LocationSettings? locationSettings}) {
    if (!_simulated) {
      return _real.getPositionStream(locationSettings: locationSettings);
    }
    late final StreamController<Position> controller;
    controller = StreamController<Position>(
      onListen: () {
        _controllers.add(controller);
        _listeners++;
        _timer ??= Timer.periodic(_tick, (_) => _onTick());
      },
      onCancel: () {
        _controllers.remove(controller);
        _listeners = (_listeners - 1).clamp(0, 1 << 30);
        if (_listeners == 0) {
          _timer?.cancel();
          _timer = null;
        }
      },
    );
    return controller.stream;
  }

  @override
  Stream<ServiceStatus> getServiceStatusStream() => _simulated
      ? Stream<ServiceStatus>.value(ServiceStatus.enabled)
      : _real.getServiceStatusStream();

  @override
  Future<LocationAccuracyStatus> requestTemporaryFullAccuracy({
    required String purposeKey,
  }) =>
      _simulated
          ? Future.value(LocationAccuracyStatus.precise)
          : _real.requestTemporaryFullAccuracy(purposeKey: purposeKey);

  @override
  Future<LocationAccuracyStatus> getLocationAccuracy() => _simulated
      ? Future.value(LocationAccuracyStatus.precise)
      : _real.getLocationAccuracy();

  @override
  Future<bool> openAppSettings() => _real.openAppSettings();

  @override
  Future<bool> openLocationSettings() => _real.openLocationSettings();
}

/// Asks the browser for the visitor's position once, at start-up.
///
/// Returns null when they say no, the browser can't tell, or nobody answers
/// in time. The demo then uses a sample spot instead.
Future<LatLng?> locateVisitor(GeolocatorPlatform real) async {
  try {
    if (!await real.isLocationServiceEnabled()) return null;
    var permission = await real.checkPermission();
    if (permission == LocationPermission.denied) {
      permission =
          await real.requestPermission().timeout(const Duration(seconds: 20));
    }
    if (permission != LocationPermission.whileInUse &&
        permission != LocationPermission.always) {
      return null;
    }
    final pos = await real
        .getCurrentPosition(
          locationSettings:
              const LocationSettings(accuracy: LocationAccuracy.high),
        )
        .timeout(const Duration(seconds: 12));
    return LatLng(pos.latitude, pos.longitude);
  } catch (_) {
    return null;
  }
}
