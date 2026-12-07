import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:logger/logger.dart';

import '../models/session_model.dart';
import '../utils/coverage_geometry.dart';

class MapService {
  static final MapService _instance = MapService._internal();

  factory MapService() {
    return _instance;
  }

  MapService._internal();

  final Logger _logger = Logger();

  Future<bool> requestLocationPermission() async {
    try {
      final permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        final result = await Geolocator.requestPermission();
        return result == LocationPermission.whileInUse ||
            result == LocationPermission.always;
      }
      return permission == LocationPermission.whileInUse ||
          permission == LocationPermission.always;
    } catch (e) {
      _logger.e('Request location permission error: $e');
      return false;
    }
  }

  Future<Position?> getCurrentPosition() async {
    try {
      final hasPermission = await requestLocationPermission();
      if (!hasPermission) return null;

      // A first fix can hang for a long time under trees or indoors, so give
      // up after 10 seconds and let the live stream take over.
      return await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.best,
        timeLimit: const Duration(seconds: 10),
      );
    } on TimeoutException {
      _logger.w('Get current position timed out after 10 seconds.');
      return null;
    } catch (e) {
      _logger.e('Get current position error: $e');
      return null;
    }
  }

  Stream<Position> getPositionStream({
    int intervalSeconds = 3,
    int distanceFilterMeters = 0,
  }) {
    final LocationSettings settings;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      // Android honours an update interval; other platforms deliver fixes at
      // their own cadence and rely on the distance filter.
      settings = AndroidSettings(
        accuracy: LocationAccuracy.best,
        distanceFilter: distanceFilterMeters,
        intervalDuration: Duration(seconds: intervalSeconds),
      );
    } else {
      settings = LocationSettings(
        accuracy: LocationAccuracy.best,
        distanceFilter: distanceFilterMeters,
      );
    }

    return Geolocator.getPositionStream(locationSettings: settings);
  }

  List<List<double>> generateCoveragePolygon(
    List<TrackingPath> paths,
    double swathWidthFeet,
  ) {
    return buildCoveragePolygon([
      for (final path in paths) GeoPoint(path.latitude, path.longitude),
    ], swathWidthFeet);
  }

  /// Distance travelled in miles. The straight hop into a point that starts a
  /// new segment (after a pause or GPS gap) is not counted.
  double calculateDistanceMiles(List<TrackingPath> paths) {
    final gapStarts = <int>{
      for (var i = 0; i < paths.length; i++)
        if (paths[i].segmentStart) i,
    };
    return pathDistanceMilesWithGaps([
      for (final path in paths) GeoPoint(path.latitude, path.longitude),
    ], gapStarts);
  }
}
