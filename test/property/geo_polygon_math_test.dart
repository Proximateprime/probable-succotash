import 'package:covertrack/utils/map_import_validator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

/// A square roughly [sideMeters] on each side, centred near Atlanta.
List<LatLng> squareRing(double sideMeters, {bool closed = false}) {
  const lat0 = 34.0;
  const lng0 = -84.0;
  final dLat = sideMeters / GeoPolygonMath.metersPerDegreeLat(lat0);
  final dLng = sideMeters / GeoPolygonMath.metersPerDegreeLng(lat0);
  final ring = [
    const LatLng(lat0, lng0),
    LatLng(lat0, lng0 + dLng),
    LatLng(lat0 + dLat, lng0 + dLng),
    LatLng(lat0 + dLat, lng0),
  ];
  if (closed) ring.add(ring.first);
  return ring;
}

List<List<double>> toGeoJsonRing(List<LatLng> ring) =>
    ring.map((p) => [p.longitude, p.latitude]).toList();

void main() {
  group('GeoPolygonMath area', () {
    test('a 100 m square is about 10,000 square meters', () {
      final area = GeoPolygonMath.ringAreaSqMeters(squareRing(100));
      expect(area, closeTo(10000, 50));
    });

    test('closed and open rings give the same area', () {
      final open = GeoPolygonMath.ringAreaSqMeters(squareRing(50));
      final closed =
          GeoPolygonMath.ringAreaSqMeters(squareRing(50, closed: true));
      expect(closed, closeTo(open, 0.001));
    });

    test('a hole is taken away from the outer ring', () {
      final outer = squareRing(100);
      final hole = squareRing(10);
      final area = GeoPolygonMath.polygonAreaSqMeters([outer, hole]);
      expect(area, closeTo(9900, 60));
    });

    test('polygonsFromGeoJson reads a Feature with a Polygon', () {
      final feature = {
        'type': 'Feature',
        'properties': <String, dynamic>{},
        'geometry': {
          'type': 'Polygon',
          'coordinates': [toGeoJsonRing(squareRing(100, closed: true))],
        },
      };
      final polygons = GeoPolygonMath.polygonsFromGeoJson(feature);
      expect(polygons, hasLength(1));
      expect(GeoPolygonMath.polygonsAreaSqMeters(polygons),
          closeTo(10000, 50));
    });

    test('polygonsFromGeoJson ignores junk', () {
      expect(GeoPolygonMath.polygonsFromGeoJson(null), isEmpty);
      expect(GeoPolygonMath.polygonsFromGeoJson('nope'), isEmpty);
      expect(
        GeoPolygonMath.polygonsFromGeoJson({'type': 'Point', 'coordinates': [1, 2]}),
        isEmpty,
      );
    });
  });

  group('GeoPolygonMath shape checks', () {
    test('a bowtie is self-intersecting', () {
      final bowtie = [
        const LatLng(0, 0),
        const LatLng(0.001, 0.001),
        const LatLng(0, 0.001),
        const LatLng(0.001, 0),
      ];
      expect(GeoPolygonMath.isSelfIntersecting(bowtie), isTrue);
    });

    test('a square is not self-intersecting', () {
      expect(GeoPolygonMath.isSelfIntersecting(squareRing(30)), isFalse);
    });

    test('pointInRing finds the middle and rejects outside points', () {
      final ring = squareRing(100);
      final mid = LatLng(
        (ring[0].latitude + ring[2].latitude) / 2,
        (ring[0].longitude + ring[2].longitude) / 2,
      );
      expect(GeoPolygonMath.pointInRing(mid, ring), isTrue);
      expect(
          GeoPolygonMath.pointInRing(const LatLng(35, -84.0), ring), isFalse);
    });

    test('pointInPolygon treats a hole as outside', () {
      const outer = [
        LatLng(0, 0),
        LatLng(0, 0.01),
        LatLng(0.01, 0.01),
        LatLng(0.01, 0),
      ];
      const hole = [
        LatLng(0.004, 0.004),
        LatLng(0.004, 0.006),
        LatLng(0.006, 0.006),
        LatLng(0.006, 0.004),
      ];
      expect(
        GeoPolygonMath.pointInPolygon(const LatLng(0.005, 0.005), [outer, hole]),
        isFalse,
      );
      expect(
        GeoPolygonMath.pointInPolygon(const LatLng(0.002, 0.002), [outer, hole]),
        isTrue,
      );
    });
  });

  group('validateBoundaryGeoJson', () {
    test('accepts a good polygon', () {
      final polygon = {
        'type': 'Polygon',
        'coordinates': [toGeoJsonRing(squareRing(40, closed: true))],
      };
      expect(GeoPolygonMath.validateBoundaryGeoJson(polygon), isNull);
    });

    test('rejects things that are not a map', () {
      expect(GeoPolygonMath.validateBoundaryGeoJson([1, 2, 3]), isNotNull);
    });

    test('rejects a point', () {
      expect(
        GeoPolygonMath.validateBoundaryGeoJson(
            {'type': 'Point', 'coordinates': [-84, 34]}),
        isNotNull,
      );
    });

    test('rejects a ring with too few positions', () {
      expect(
        GeoPolygonMath.validateBoundaryGeoJson({
          'type': 'Polygon',
          'coordinates': [
            [
              [-84, 34],
              [-84.001, 34],
              [-84, 34],
            ]
          ],
        }),
        isNotNull,
      );
    });

    test('rejects coordinates that look swapped or out of range', () {
      expect(
        GeoPolygonMath.validateBoundaryGeoJson({
          'type': 'Polygon',
          'coordinates': [
            [
              [34, -184],
              [34.001, -184],
              [34.001, -184.001],
              [34, -184],
            ]
          ],
        }),
        isNotNull,
      );
    });

    test('rejects a feature collection with no polygons', () {
      expect(
        GeoPolygonMath.validateBoundaryGeoJson({
          'type': 'FeatureCollection',
          'features': <dynamic>[],
        }),
        isNotNull,
      );
    });
  });

  group('FriendlyError', () {
    test('strips the Exception prefix from service messages', () {
      expect(
        FriendlyError.message(
            Exception("You don't have permission to change this property.")),
        "You don't have permission to change this property.",
      );
    });

    test('hides technical errors behind the fallback', () {
      expect(
        FriendlyError.message(
          Exception('PostgrestException(message: boom, code: PGRST116)'),
          fallback: 'Could not save.',
        ),
        'Could not save.',
      );
    });

    test('network errors get a connection message', () {
      expect(
        FriendlyError.message(
            Exception('SocketException: Failed host lookup: example.com')),
        contains('internet'),
      );
    });
  });
}
