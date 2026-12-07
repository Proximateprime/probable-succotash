import 'dart:math' as math;

import 'package:latlong2/latlong.dart';
import 'package:turf/turf.dart';

class RecommendedPathGenerationResult {
  final Map<String, dynamic> geoJson;
  final List<List<LatLng>> previewSegments;
  final bool usedFallback;

  const RecommendedPathGenerationResult({
    required this.geoJson,
    required this.previewSegments,
    required this.usedFallback,
  });
}

/// Thrown when no safe guidance path can be built. [message] is written for
/// the user.
class RecommendedPathException implements Exception {
  const RecommendedPathException(this.message);

  final String message;

  @override
  String toString() => message;
}

class RecommendedPathService {
  static const double defaultSwathWidthFeet = 15.0;

  /// Builds back-and-forth guidance rows inside [boundaryGeoJson] that skip
  /// every exclusion zone.
  ///
  /// Throws [RecommendedPathException] when no safe path can be made, so a
  /// path that crosses the boundary or a no-spray zone is never saved.
  RecommendedPathGenerationResult generate({
    required Map<String, dynamic> boundaryGeoJson,
    required List<Map<String, dynamic>> exclusionZones,
    required double swathWidthFeet,
  }) {
    final boundaryRings = _readPolygonRings(boundaryGeoJson);
    if (boundaryRings.isEmpty) {
      throw const RecommendedPathException(
        'The property boundary could not be read. Redraw the outer boundary and try again.',
      );
    }
    final exclusionRings = _readExclusionRings(exclusionZones);

    try {
      final complex = _generateComplex(
        boundaryGeoJson: boundaryGeoJson,
        exclusionZones: exclusionZones,
        swathWidthFeet: swathWidthFeet,
      );

      if (complex.previewSegments.isNotEmpty &&
          _isSafe(complex.previewSegments, boundaryRings, exclusionRings)) {
        return complex;
      }
    } catch (_) {
      // Fall through to the plain-Dart row clipper below.
    }

    final fallback = _generateFallback(
      boundaryRings: boundaryRings,
      exclusionRings: exclusionRings,
      swathWidthFeet: swathWidthFeet,
    );

    if (fallback.previewSegments.isEmpty) {
      throw const RecommendedPathException(
        'No spray rows fit inside this boundary. Check the outer boundary and exclusion zones, then try again.',
      );
    }
    if (!_isSafe(fallback.previewSegments, boundaryRings, exclusionRings)) {
      throw const RecommendedPathException(
        'CoverTrack could not build a path that stays inside the boundary and out of the no-spray zones.',
      );
    }
    return fallback;
  }

  RecommendedPathGenerationResult _generateComplex({
    required Map<String, dynamic> boundaryGeoJson,
    required List<Map<String, dynamic>> exclusionZones,
    required double swathWidthFeet,
  }) {
    final boundary = _asPolygon(boundaryGeoJson);
    final boundaryLine = polygonToLine(boundary);
    final exclusions = _extractExclusionPolygons(exclusionZones);

    final areaBounds = bbox(boundary, recompute: true);
    final minLng = areaBounds[0]!.toDouble();
    final minLat = areaBounds[1]!.toDouble();
    final maxLng = areaBounds[2]!.toDouble();
    final maxLat = areaBounds[3]!.toDouble();

    final spacingMeters =
        (swathWidthFeet <= 0 ? defaultSwathWidthFeet : swathWidthFeet) * 0.3048;
    final double spacingDegrees =
        math.max(lengthToDegrees(spacingMeters, Unit.meters).toDouble(), 1e-6);

    final padLng = math.max((maxLng - minLng) * 0.02, 0.0002);
    final totalRows = ((maxLat - minLat) / spacingDegrees).ceil() + 1;

    var leftToRight = true;
    final outputSegments = <List<Position>>[];

    for (var row = 0; row < totalRows; row++) {
      final lat = minLat + (row * spacingDegrees);
      if (lat > maxLat + 1e-9) {
        break;
      }

      final rowStart = Position.of([
        leftToRight ? minLng - padLng : maxLng + padLng,
        lat,
      ]);
      final rowEnd = Position.of([
        leftToRight ? maxLng + padLng : minLng - padLng,
        lat,
      ]);
      final scanLine = LineString(coordinates: [rowStart, rowEnd]);

      final intersections = lineIntersect(scanLine, boundaryLine)
          .features
          .map((f) => f.geometry?.coordinates)
          .whereType<Position>()
          .toList(growable: false);

      if (intersections.length < 2) {
        leftToRight = !leftToRight;
        continue;
      }

      final ordered = List<Position>.from(intersections)
        ..sort((a, b) => a.lng.compareTo(b.lng));

      for (var i = 0; i < ordered.length - 1; i += 2) {
        var a = ordered[i];
        var b = ordered[i + 1];
        if (!leftToRight) {
          final temp = a;
          a = b;
          b = temp;
        }

        final midpoint = _lerpPosition(a, b, 0.5);
        if (!booleanPointInPolygon(midpoint, boundary)) {
          continue;
        }

        final clippedPieces = _subtractExclusions(a, b, exclusions);
        for (final piece in clippedPieces) {
          final start = piece[0];
          final end = piece[1];
          if (_distanceSq(start, end) < 1e-16) {
            continue;
          }
          outputSegments.add([start, end]);
        }
      }

      leftToRight = !leftToRight;
    }

    return _toResult(outputSegments, usedFallback: false);
  }

  List<List<Position>> _subtractExclusions(
    Position start,
    Position end,
    List<Polygon> exclusions,
  ) {
    var pieces = <List<Position>>[
      [start, end]
    ];

    for (final exclusion in exclusions) {
      if (pieces.isEmpty) {
        break;
      }

      final next = <List<Position>>[];
      for (final piece in pieces) {
        next.addAll(_subtractOneExclusion(piece[0], piece[1], exclusion));
      }
      pieces = next;
    }

    return pieces;
  }

  List<List<Position>> _subtractOneExclusion(
    Position start,
    Position end,
    Polygon exclusion,
  ) {
    final line = LineString(coordinates: [start, end]);
    final exclusionLine = polygonToLine(exclusion);
    final intersections = lineIntersect(line, exclusionLine)
        .features
        .map((f) => f.geometry?.coordinates)
        .whereType<Position>()
        .toList(growable: false);

    final splitTs = <double>{0.0, 1.0};
    for (final point in intersections) {
      splitTs.add(_projectT(start, end, point));
    }

    final sorted = splitTs.toList(growable: false)..sort();
    final kept = <List<Position>>[];

    for (var i = 0; i < sorted.length - 1; i++) {
      final t0 = sorted[i];
      final t1 = sorted[i + 1];
      if (t1 - t0 < 1e-6) {
        continue;
      }

      final mid = _lerpPosition(start, end, (t0 + t1) / 2);
      final insideExclusion = booleanPointInPolygon(mid, exclusion);
      if (!insideExclusion) {
        kept.add([
          _lerpPosition(start, end, t0),
          _lerpPosition(start, end, t1),
        ]);
      }
    }

    return kept;
  }

  /// Plain-Dart fallback: each row is clipped to the boundary by pairing its
  /// crossings with the boundary edges (even-odd rule, so holes work), then
  /// every exclusion zone is cut out of it the same way.
  RecommendedPathGenerationResult _generateFallback({
    required List<List<LatLng>> boundaryRings,
    required List<List<List<LatLng>>> exclusionRings,
    required double swathWidthFeet,
  }) {
    var minLat = double.infinity;
    var maxLat = -double.infinity;
    for (final ring in boundaryRings) {
      for (final p in ring) {
        minLat = math.min(minLat, p.latitude);
        maxLat = math.max(maxLat, p.latitude);
      }
    }
    if (!minLat.isFinite || !maxLat.isFinite || maxLat <= minLat) {
      return _toResult(const [], usedFallback: true);
    }

    final spacingMeters =
        (swathWidthFeet <= 0 ? defaultSwathWidthFeet : swathWidthFeet) * 0.3048;
    // Metres per degree of latitude (close enough at property scale).
    const metersPerDegreeLat = 111132.954;
    final spacingDegrees = math.max(spacingMeters / metersPerDegreeLat, 1e-7);

    final outputSegments = <List<Position>>[];
    var leftToRight = true;
    // Start half a swath in so the first row is not on the edge itself.
    final rowCount = ((maxLat - minLat) / spacingDegrees).floor() + 1;
    if (rowCount > 20000) {
      return _toResult(const [], usedFallback: true);
    }

    for (var row = 0; row < rowCount; row++) {
      final lat = minLat + (spacingDegrees / 2) + (row * spacingDegrees);
      if (lat >= maxLat) break;

      var kept = scanlineIntervals(lat, boundaryRings);
      for (final zone in exclusionRings) {
        if (kept.isEmpty) break;
        kept = subtractIntervals(kept, scanlineIntervals(lat, zone));
      }

      final rowSegments = <List<Position>>[];
      for (final interval in kept) {
        if (interval[1] - interval[0] < 1e-8) continue;
        rowSegments.add([
          Position.of([interval[0], lat]),
          Position.of([interval[1], lat]),
        ]);
      }
      if (rowSegments.isEmpty) continue;

      if (!leftToRight) {
        for (final segment in rowSegments.reversed) {
          outputSegments.add([segment[1], segment[0]]);
        }
      } else {
        outputSegments.addAll(rowSegments);
      }
      leftToRight = !leftToRight;
    }

    return _toResult(outputSegments, usedFallback: true);
  }

  /// Longitude intervals `[start, end]` where the horizontal line at [lat]
  /// is inside the polygon made of [rings] (even-odd rule).
  static List<List<double>> scanlineIntervals(
    double lat,
    List<List<LatLng>> rings,
  ) {
    final crossings = <double>[];
    for (final ring in rings) {
      final n = ring.length;
      if (n < 3) continue;
      for (var i = 0; i < n; i++) {
        final a = ring[i];
        final b = ring[(i + 1) % n];
        if ((a.latitude > lat) != (b.latitude > lat)) {
          final t = (lat - a.latitude) / (b.latitude - a.latitude);
          crossings.add(a.longitude + t * (b.longitude - a.longitude));
        }
      }
    }
    crossings.sort();
    final intervals = <List<double>>[];
    for (var i = 0; i + 1 < crossings.length; i += 2) {
      intervals.add([crossings[i], crossings[i + 1]]);
    }
    return intervals;
  }

  /// Removes [cuts] from [intervals]. Both lists hold sorted `[start, end]`
  /// pairs.
  static List<List<double>> subtractIntervals(
    List<List<double>> intervals,
    List<List<double>> cuts,
  ) {
    if (cuts.isEmpty) return intervals;
    final result = <List<double>>[];
    for (final interval in intervals) {
      var pieces = <List<double>>[
        [interval[0], interval[1]]
      ];
      for (final cut in cuts) {
        final next = <List<double>>[];
        for (final piece in pieces) {
          if (cut[1] <= piece[0] || cut[0] >= piece[1]) {
            next.add(piece);
            continue;
          }
          if (cut[0] > piece[0]) next.add([piece[0], cut[0]]);
          if (cut[1] < piece[1]) next.add([cut[1], piece[1]]);
        }
        pieces = next;
      }
      result.addAll(pieces);
    }
    return result;
  }

  /// Checks a few points along every row: each must be inside the boundary
  /// and outside every exclusion zone.
  bool _isSafe(
    List<List<LatLng>> segments,
    List<List<LatLng>> boundaryRings,
    List<List<List<LatLng>>> exclusionRings,
  ) {
    for (final segment in segments) {
      for (var i = 0; i < segment.length - 1; i++) {
        final a = segment[i];
        final b = segment[i + 1];
        for (final t in const [0.1, 0.5, 0.9]) {
          final probe = LatLng(
            a.latitude + (b.latitude - a.latitude) * t,
            a.longitude + (b.longitude - a.longitude) * t,
          );
          if (!_insideRings(probe, boundaryRings)) return false;
          for (final zone in exclusionRings) {
            if (_insideRings(probe, zone)) return false;
          }
        }
      }
    }
    return true;
  }

  static bool _insideRings(LatLng point, List<List<LatLng>> rings) {
    var inside = false;
    for (final ring in rings) {
      final n = ring.length;
      if (n < 3) continue;
      for (var i = 0, j = n - 1; i < n; j = i++) {
        final yi = ring[i].latitude;
        final yj = ring[j].latitude;
        if ((yi > point.latitude) != (yj > point.latitude)) {
          final xi = ring[i].longitude;
          final xj = ring[j].longitude;
          final crossX =
              xi + (point.latitude - yi) * (xj - xi) / (yj - yi);
          if (point.longitude < crossX) inside = !inside;
        }
      }
    }
    return inside;
  }

  /// Rings of a GeoJSON Polygon (or a `{polygon: ...}` zone) as [LatLng]s,
  /// without the closing vertex. Empty when unreadable.
  static List<List<LatLng>> _readPolygonRings(Map<String, dynamic> geoJson) {
    final source =
        geoJson['polygon'] is Map ? geoJson['polygon'] as Map : geoJson;
    if (source['type'] != 'Polygon') return const [];
    final coordinates = source['coordinates'];
    if (coordinates is! List) return const [];

    final rings = <List<LatLng>>[];
    for (final ringNode in coordinates) {
      if (ringNode is! List) continue;
      final ring = <LatLng>[];
      for (final vertex in ringNode) {
        if (vertex is List &&
            vertex.length >= 2 &&
            vertex[0] is num &&
            vertex[1] is num) {
          ring.add(LatLng(
            (vertex[1] as num).toDouble(),
            (vertex[0] as num).toDouble(),
          ));
        }
      }
      if (ring.length >= 2 &&
          ring.first.latitude == ring.last.latitude &&
          ring.first.longitude == ring.last.longitude) {
        ring.removeLast();
      }
      if (ring.length >= 3) rings.add(ring);
    }
    return rings;
  }

  static List<List<List<LatLng>>> _readExclusionRings(
    List<Map<String, dynamic>> exclusionZones,
  ) {
    final out = <List<List<LatLng>>>[];
    for (final zone in exclusionZones) {
      final rings = _readPolygonRings(zone);
      if (rings.isNotEmpty) out.add(rings);
    }
    return out;
  }

  RecommendedPathGenerationResult _toResult(
    List<List<Position>> segments, {
    required bool usedFallback,
  }) {
    final validSegments = segments
        .where((segment) => segment.length >= 2)
        .toList(growable: false);

    final featureCollection = {
      'type': 'FeatureCollection',
      'features': validSegments
          .map(
            (segment) => {
              'type': 'Feature',
              'properties': const <String, dynamic>{},
              'geometry': {
                'type': 'LineString',
                'coordinates':
                    segment.map((p) => [p.lng, p.lat]).toList(growable: false),
              },
            },
          )
          .toList(growable: false),
    };

    final previewSegments = validSegments
        .map(
          (segment) => segment
              .map((p) => LatLng(p.lat.toDouble(), p.lng.toDouble()))
              .toList(growable: false),
        )
        .toList(growable: false);

    return RecommendedPathGenerationResult(
      geoJson: featureCollection,
      previewSegments: previewSegments,
      usedFallback: usedFallback,
    );
  }

  Polygon _asPolygon(Map<String, dynamic> geoJson) {
    final rawCoordinates = geoJson['coordinates'];
    if (geoJson['type'] != 'Polygon' || rawCoordinates is! List) {
      throw Exception('Expected GeoJSON Polygon');
    }

    final rings = <List<Position>>[];
    for (final ringNode in rawCoordinates) {
      if (ringNode is! List) {
        continue;
      }

      final ring = <Position>[];
      for (final vertex in ringNode) {
        if (vertex is List && vertex.length >= 2) {
          final lng = (vertex[0] as num).toDouble();
          final lat = (vertex[1] as num).toDouble();
          ring.add(Position.of([lng, lat]));
        }
      }

      if (ring.length >= 3) {
        if (ring.first != ring.last) {
          ring.add(ring.first);
        }
        rings.add(ring);
      }
    }

    if (rings.isEmpty) {
      throw Exception('Polygon has no valid coordinates');
    }

    return Polygon(coordinates: rings);
  }

  List<Polygon> _extractExclusionPolygons(
    List<Map<String, dynamic>> exclusionZones,
  ) {
    return exclusionZones
        .map((zone) {
          if (zone['type'] == 'Polygon') {
            return zone;
          }

          final polygon = zone['polygon'];
          if (polygon is Map<String, dynamic> && polygon['type'] == 'Polygon') {
            return polygon;
          }

          return null;
        })
        .whereType<Map<String, dynamic>>()
        .map(_asPolygon)
        .toList(growable: false);
  }

  Position _lerpPosition(Position a, Position b, double t) {
    return Position.of([
      a.lng + ((b.lng - a.lng) * t),
      a.lat + ((b.lat - a.lat) * t),
    ]);
  }

  double _projectT(Position start, Position end, Position point) {
    final dx = end.lng - start.lng;
    final dy = end.lat - start.lat;

    if (dx.abs() >= dy.abs()) {
      if (dx.abs() < 1e-12) {
        return 0.0;
      }
      return ((point.lng - start.lng) / dx).clamp(0.0, 1.0).toDouble();
    }

    if (dy.abs() < 1e-12) {
      return 0.0;
    }
    return ((point.lat - start.lat) / dy).clamp(0.0, 1.0).toDouble();
  }

  double _distanceSq(Position a, Position b) {
    final dx = b.lng - a.lng;
    final dy = b.lat - a.lat;
    return ((dx * dx) + (dy * dy)).toDouble();
  }
}
