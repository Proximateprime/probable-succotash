import 'dart:convert';
import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

class MapImportValidationResult {
  final bool isValid;
  final String? errorMessage;
  final double? estimatedAreaAcres;

  const MapImportValidationResult({
    required this.isValid,
    this.errorMessage,
    this.estimatedAreaAcres,
  });
}

class _TierLimits {
  final int maxBytes;
  final double? maxAreaAcres;

  const _TierLimits({
    required this.maxBytes,
    required this.maxAreaAcres,
  });
}

class MapImportValidator {
  static const int _mb = 1024 * 1024;
  static const double _sqmPerAcre = 4046.8564224;
  static const String _tryAgainHint =
      'Use a smaller area, or upgrade your plan.';

  static MapImportValidationResult validate({
    required String tier,
    required List<int> geoFileBytes,
    required String geoFileExtension,
    List<int>? orthomosaicBytes,
  }) {
    final limits = _limitsForTier(tier);
    final totalBytes = geoFileBytes.length + (orthomosaicBytes?.length ?? 0);

    if (totalBytes > limits.maxBytes) {
      return MapImportValidationResult(
        isValid: false,
        errorMessage: 'These files add up to ${_formatMb(totalBytes)} MB. '
            'Your plan allows ${_formatMb(limits.maxBytes)} MB. $_tryAgainHint',
      );
    }

    final estimatedAreaAcres = _estimateAreaAcres(
      geoFileBytes: geoFileBytes,
      geoFileExtension: geoFileExtension,
    );

    if (estimatedAreaAcres != null &&
        limits.maxAreaAcres != null &&
        estimatedAreaAcres > limits.maxAreaAcres!) {
      return MapImportValidationResult(
        isValid: false,
        errorMessage:
            'This map covers about ${estimatedAreaAcres.toStringAsFixed(1)} acres. '
            'Your plan allows ${limits.maxAreaAcres!.toStringAsFixed(0)} acres. $_tryAgainHint',
        estimatedAreaAcres: estimatedAreaAcres,
      );
    }

    return MapImportValidationResult(
      isValid: true,
      estimatedAreaAcres: estimatedAreaAcres,
    );
  }

  static _TierLimits _limitsForTier(String tier) {
    final normalized = tier.trim().toLowerCase();

    // Hobbyist
    if (normalized == 'hobby' || normalized == 'hobbyist') {
      return const _TierLimits(maxBytes: 50 * _mb, maxAreaAcres: 5);
    }

    // Solo Professional
    if (normalized == 'solo' ||
        normalized == 'solo_professional' ||
        normalized == 'soloprofessional') {
      return const _TierLimits(maxBytes: 150 * _mb, maxAreaAcres: 50);
    }

    // Premium Solo
    if (normalized == 'premium' ||
        normalized == 'premium_solo' ||
        normalized == 'premiumsolo') {
      return const _TierLimits(maxBytes: 500 * _mb, maxAreaAcres: 200);
    }

    // Individual Large Land (very high / practical no limit)
    if (normalized == 'large' ||
        normalized == 'large_individual' ||
        normalized == 'largeindividual' ||
        normalized == 'individual_large_land') {
      return const _TierLimits(maxBytes: 500 * _mb, maxAreaAcres: null);
    }

    // Corporate
    if (normalized == 'corporate') {
      return const _TierLimits(maxBytes: 500 * _mb, maxAreaAcres: 200);
    }

    // Legacy fallback: treat old "individual" tier as Solo Professional.
    if (normalized == 'individual') {
      return const _TierLimits(maxBytes: 150 * _mb, maxAreaAcres: 50);
    }

    return const _TierLimits(maxBytes: 50 * _mb, maxAreaAcres: 5);
  }

  /// Whole megabytes, rounded up so a file just over the limit never reads
  /// as equal to it.
  static String _formatMb(int bytes) => (bytes / _mb).ceil().toString();

  static double? _estimateAreaAcres({
    required List<int> geoFileBytes,
    required String geoFileExtension,
  }) {
    try {
      final extension = geoFileExtension.trim().toLowerCase();
      final text = utf8.decode(geoFileBytes);

      double sqMeters;
      if (extension == 'geojson' || extension == 'json') {
        final polygons = GeoPolygonMath.polygonsFromGeoJson(jsonDecode(text));
        if (polygons.isEmpty) return null;
        sqMeters = GeoPolygonMath.polygonsAreaSqMeters(polygons);
      } else if (extension == 'kml') {
        final area = _kmlAreaSqMeters(text);
        if (area == null) return null;
        sqMeters = area;
      } else {
        return null;
      }

      if (sqMeters <= 0) return null;
      return sqMeters / _sqmPerAcre;
    } catch (_) {
      return null;
    }
  }

  /// True polygon area of a KML file: outer rings added, inner rings
  /// (holes) taken away. Returns null when the file has no polygon.
  static double? _kmlAreaSqMeters(String text) {
    final polygonBlocks = RegExp(
      r'<Polygon[\s\S]*?</Polygon>',
      caseSensitive: false,
    ).allMatches(text).toList();

    var total = 0.0;
    var found = false;

    if (polygonBlocks.isNotEmpty) {
      for (final block in polygonBlocks) {
        final body = block.group(0) ?? '';
        final outer = RegExp(
          r'<outerBoundaryIs>([\s\S]*?)</outerBoundaryIs>',
          caseSensitive: false,
        ).allMatches(body);
        for (final match in outer) {
          final ring = _extractKmlPoints(match.group(1) ?? '');
          if (ring.length >= 3) {
            total += GeoPolygonMath.ringAreaSqMeters(ring);
            found = true;
          }
        }
        final inner = RegExp(
          r'<innerBoundaryIs>([\s\S]*?)</innerBoundaryIs>',
          caseSensitive: false,
        ).allMatches(body);
        for (final match in inner) {
          final ring = _extractKmlPoints(match.group(1) ?? '');
          if (ring.length >= 3) {
            total -= GeoPolygonMath.ringAreaSqMeters(ring);
          }
        }
      }
    } else {
      // No <Polygon> wrapper: treat each coordinates block as one ring.
      final blocks = RegExp(
        r'<coordinates>[\s\S]*?</coordinates>',
        caseSensitive: false,
      ).allMatches(text);
      for (final block in blocks) {
        final ring = _extractKmlPoints(block.group(0) ?? '');
        if (ring.length >= 3) {
          total += GeoPolygonMath.ringAreaSqMeters(ring);
          found = true;
        }
      }
    }

    if (!found) return null;
    return total < 0 ? 0 : total;
  }

  static List<LatLng> _extractKmlPoints(String text) {
    final points = <LatLng>[];
    final coordinateBlocks = RegExp(
      r'<coordinates>([\s\S]*?)</coordinates>',
      caseSensitive: false,
    ).allMatches(text);

    for (final block in coordinateBlocks) {
      final raw = (block.group(1) ?? '').trim();
      if (raw.isEmpty) continue;

      final entries = raw.split(RegExp(r'\s+'));
      for (final entry in entries) {
        final parts = entry.split(',');
        if (parts.length < 2) continue;

        final lng = double.tryParse(parts[0]);
        final lat = double.tryParse(parts[1]);
        if (lat == null || lng == null) continue;

        points.add(LatLng(lat, lng));
      }
    }

    return points;
  }
}

/// Plain-Dart polygon helpers shared by the map import, the property page
/// and the draw screens. All maths runs on a local flat projection in
/// metres, which is accurate to well under 1% for property-sized areas.
class GeoPolygonMath {
  GeoPolygonMath._();

  static const double sqMetersPerAcre = 4046.8564224;

  /// Metres per degree of latitude at [latDeg].
  static double metersPerDegreeLat(double latDeg) {
    final phi = latDeg * math.pi / 180;
    return 111132.954 - 559.822 * math.cos(2 * phi) + 1.175 * math.cos(4 * phi);
  }

  /// Metres per degree of longitude at [latDeg].
  static double metersPerDegreeLng(double latDeg) {
    final phi = latDeg * math.pi / 180;
    return 111412.84 * math.cos(phi) - 93.5 * math.cos(3 * phi);
  }

  /// Ring without the repeated closing vertex and without consecutive
  /// duplicate points.
  static List<LatLng> openRing(List<LatLng> ring) {
    final out = <LatLng>[];
    for (final p in ring) {
      if (out.isNotEmpty && _same(out.last, p)) continue;
      out.add(p);
    }
    if (out.length >= 2 && _same(out.first, out.last)) {
      out.removeLast();
    }
    return out;
  }

  static bool _same(LatLng a, LatLng b) =>
      (a.latitude - b.latitude).abs() < 1e-10 &&
      (a.longitude - b.longitude).abs() < 1e-10;

  /// Projects [ring] to metres around its first point.
  static List<math.Point<double>> _project(List<LatLng> ring) {
    if (ring.isEmpty) return const [];
    var latSum = 0.0;
    for (final p in ring) {
      latSum += p.latitude;
    }
    final refLat = latSum / ring.length;
    final ky = metersPerDegreeLat(refLat);
    final kx = metersPerDegreeLng(refLat);
    final origin = ring.first;
    return [
      for (final p in ring)
        math.Point<double>(
          (p.longitude - origin.longitude) * kx,
          (p.latitude - origin.latitude) * ky,
        ),
    ];
  }

  /// Area of a single ring in square metres (always positive).
  static double ringAreaSqMeters(List<LatLng> ring) {
    final open = openRing(ring);
    if (open.length < 3) return 0;
    final pts = _project(open);
    var twice = 0.0;
    for (var i = 0; i < pts.length; i++) {
      final a = pts[i];
      final b = pts[(i + 1) % pts.length];
      twice += (a.x * b.y) - (b.x * a.y);
    }
    return twice.abs() / 2;
  }

  /// Area of a polygon given as rings (first ring outer, the rest holes).
  static double polygonAreaSqMeters(List<List<LatLng>> rings) {
    if (rings.isEmpty) return 0;
    var area = ringAreaSqMeters(rings.first);
    for (var i = 1; i < rings.length; i++) {
      area -= ringAreaSqMeters(rings[i]);
    }
    return area < 0 ? 0 : area;
  }

  /// Total area of several polygons in square metres.
  static double polygonsAreaSqMeters(List<List<List<LatLng>>> polygons) {
    var total = 0.0;
    for (final polygon in polygons) {
      total += polygonAreaSqMeters(polygon);
    }
    return total;
  }

  /// Even-odd point in ring test (ring may be open or closed).
  static bool pointInRing(LatLng point, List<LatLng> ring) {
    final open = openRing(ring);
    if (open.length < 3) return false;
    var inside = false;
    final x = point.longitude;
    final y = point.latitude;
    for (var i = 0, j = open.length - 1; i < open.length; j = i++) {
      final xi = open[i].longitude;
      final yi = open[i].latitude;
      final xj = open[j].longitude;
      final yj = open[j].latitude;
      if ((yi > y) != (yj > y)) {
        final crossX = xi + (y - yi) * (xj - xi) / (yj - yi);
        if (x < crossX) inside = !inside;
      }
    }
    return inside;
  }

  /// Point in polygon with holes (even-odd over all rings).
  static bool pointInPolygon(LatLng point, List<List<LatLng>> rings) {
    var inside = false;
    for (final ring in rings) {
      if (pointInRing(point, ring)) inside = !inside;
    }
    return inside;
  }

  /// True when any two non-neighbouring edges of [ring] cross or touch.
  static bool isSelfIntersecting(List<LatLng> ring) {
    final open = openRing(ring);
    final n = open.length;
    if (n < 4) return false;
    final pts = _project(open);
    for (var i = 0; i < n; i++) {
      final a1 = pts[i];
      final a2 = pts[(i + 1) % n];
      for (var j = i + 1; j < n; j++) {
        if (j == i + 1) continue;
        if (i == 0 && j == n - 1) continue;
        final b1 = pts[j];
        final b2 = pts[(j + 1) % n];
        if (segmentsIntersect(a1, a2, b1, b2)) return true;
      }
    }
    return false;
  }

  /// Segment intersection test, including touching and collinear overlap.
  static bool segmentsIntersect(
    math.Point<double> p1,
    math.Point<double> p2,
    math.Point<double> q1,
    math.Point<double> q2,
  ) {
    const eps = 1e-9;
    double cross(math.Point<double> o, math.Point<double> a,
            math.Point<double> b) =>
        (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x);
    bool onSegment(math.Point<double> a, math.Point<double> b,
            math.Point<double> c) =>
        math.min(a.x, b.x) - eps <= c.x &&
        c.x <= math.max(a.x, b.x) + eps &&
        math.min(a.y, b.y) - eps <= c.y &&
        c.y <= math.max(a.y, b.y) + eps;
    int sign(double v) => v > eps ? 1 : (v < -eps ? -1 : 0);

    final d1 = sign(cross(q1, q2, p1));
    final d2 = sign(cross(q1, q2, p2));
    final d3 = sign(cross(p1, p2, q1));
    final d4 = sign(cross(p1, p2, q2));

    if (d1 * d2 < 0 && d3 * d4 < 0) return true;
    if (d1 == 0 && onSegment(q1, q2, p1)) return true;
    if (d2 == 0 && onSegment(q1, q2, p2)) return true;
    if (d3 == 0 && onSegment(p1, p2, q1)) return true;
    if (d4 == 0 && onSegment(p1, p2, q2)) return true;
    return false;
  }

  /// Every polygon in a GeoJSON value, as rings of [LatLng] (outer first).
  /// Handles Polygon, MultiPolygon, Feature, FeatureCollection and
  /// GeometryCollection. Anything malformed is skipped.
  static List<List<List<LatLng>>> polygonsFromGeoJson(dynamic node) {
    final out = <List<List<LatLng>>>[];

    List<LatLng>? readRing(dynamic raw) {
      if (raw is! List) return null;
      final ring = <LatLng>[];
      for (final c in raw) {
        if (c is List && c.length >= 2 && c[0] is num && c[1] is num) {
          ring.add(LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()));
        }
      }
      return ring.length >= 3 ? ring : null;
    }

    List<List<LatLng>>? readPolygon(dynamic raw) {
      if (raw is! List || raw.isEmpty) return null;
      final rings = <List<LatLng>>[];
      for (var i = 0; i < raw.length; i++) {
        final ring = readRing(raw[i]);
        if (ring == null) {
          if (i == 0) return null;
          continue;
        }
        rings.add(ring);
      }
      return rings.isEmpty ? null : rings;
    }

    void visit(dynamic value) {
      if (value is! Map) return;
      final type = value['type']?.toString();
      if (type == 'Polygon') {
        final polygon = readPolygon(value['coordinates']);
        if (polygon != null) out.add(polygon);
      } else if (type == 'MultiPolygon') {
        final coords = value['coordinates'];
        if (coords is List) {
          for (final raw in coords) {
            final polygon = readPolygon(raw);
            if (polygon != null) out.add(polygon);
          }
        }
      } else if (type == 'Feature') {
        visit(value['geometry']);
      } else if (type == 'FeatureCollection') {
        final features = value['features'];
        if (features is List) {
          for (final feature in features) {
            visit(feature);
          }
        }
      } else if (type == 'GeometryCollection') {
        final geometries = value['geometries'];
        if (geometries is List) {
          for (final geometry in geometries) {
            visit(geometry);
          }
        }
      }
    }

    visit(node);
    return out;
  }

  /// Checks that [decoded] is a usable GeoJSON boundary. Returns a friendly
  /// message for the user, or null when it is fine.
  static String? validateBoundaryGeoJson(dynamic decoded) {
    if (decoded is! Map) {
      return "That file isn't a GeoJSON map. Export the boundary as GeoJSON and try again.";
    }
    const allowed = {'Polygon', 'MultiPolygon', 'Feature', 'FeatureCollection'};
    final type = decoded['type']?.toString();
    if (type == null || !allowed.contains(type)) {
      return 'That file has no property outline. CoverTrack needs a Polygon or MultiPolygon boundary.';
    }

    String? problem;

    void checkRing(dynamic ring) {
      if (problem != null) return;
      if (ring is! List || ring.length < 4) {
        problem =
            'The outline in that file has too few points. Each boundary needs at least 4 positions.';
        return;
      }
      for (final c in ring) {
        if (c is! List || c.length < 2 || c[0] is! num || c[1] is! num) {
          problem =
              'Some points in that file are not valid numbers. Try exporting the map again.';
          return;
        }
        final lng = (c[0] as num).toDouble();
        final lat = (c[1] as num).toDouble();
        if (!lng.isFinite ||
            !lat.isFinite ||
            lng.abs() > 180 ||
            lat.abs() > 90) {
          problem =
              'Some coordinates in that file are out of range. Make sure the map uses longitude and latitude (WGS84).';
          return;
        }
      }
    }

    void checkPolygonCoords(dynamic coords) {
      if (coords is! List || coords.isEmpty) {
        problem ??=
            'The outline in that file is empty. Try exporting the map again.';
        return;
      }
      for (final ring in coords) {
        checkRing(ring);
      }
    }

    var polygonCount = 0;

    void visitGeometry(dynamic geometry) {
      if (problem != null || geometry is! Map) return;
      final geometryType = geometry['type']?.toString();
      if (geometryType == 'Polygon') {
        polygonCount++;
        checkPolygonCoords(geometry['coordinates']);
      } else if (geometryType == 'MultiPolygon') {
        final coords = geometry['coordinates'];
        if (coords is! List || coords.isEmpty) {
          problem ??=
              'The outline in that file is empty. Try exporting the map again.';
          return;
        }
        for (final polygon in coords) {
          polygonCount++;
          checkPolygonCoords(polygon);
        }
      }
    }

    if (type == 'Polygon' || type == 'MultiPolygon') {
      visitGeometry(decoded);
    } else if (type == 'Feature') {
      visitGeometry(decoded['geometry']);
    } else {
      final features = decoded['features'];
      if (features is List) {
        for (final feature in features) {
          if (feature is Map) visitGeometry(feature['geometry']);
        }
      }
    }

    if (problem != null) return problem;
    if (polygonCount == 0) {
      return 'That file has no property outline. CoverTrack needs a Polygon or MultiPolygon boundary.';
    }
    return null;
  }
}

/// Turns an error into text that is safe to show the user.
///
/// Service errors that were written for people (for example "You don't have
/// permission to change this property.") are shown as they are, without the
/// "Exception: " prefix. Technical errors fall back to [fallback].
class FriendlyError {
  FriendlyError._();

  static String message(
    Object error, {
    String fallback = 'Something went wrong. Please try again.',
  }) {
    var text = error.toString().trim();
    if (text.startsWith('Exception: ')) {
      text = text.substring('Exception: '.length).trim();
    }

    final lower = text.toLowerCase();
    if (lower.contains('socketexception') ||
        lower.contains('failed host lookup') ||
        lower.contains('clientexception') ||
        lower.contains('network is unreachable') ||
        lower.contains('connection refused') ||
        lower.contains('timed out')) {
      return 'No internet connection. Check your signal and try again.';
    }

    final looksTechnical = text.isEmpty ||
        text.length > 160 ||
        text.contains('\n') ||
        lower.contains('postgrest') ||
        lower.contains('pgrst') ||
        lower.contains('exception') ||
        lower.contains('error:') ||
        lower.contains('null check') ||
        lower.contains('type \'') ||
        lower.contains('instance of');
    return looksTechnical ? fallback : text;
  }
}
