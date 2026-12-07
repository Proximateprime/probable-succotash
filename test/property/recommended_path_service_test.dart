import 'package:covertrack/services/recommended_path_service.dart';
import 'package:covertrack/utils/map_import_validator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

List<List<double>> ring(List<LatLng> points) {
  final out = points.map((p) => [p.longitude, p.latitude]).toList();
  out.add([points.first.longitude, points.first.latitude]);
  return out;
}

/// Pulls every [lat, lng] point out of the generated LineString or
/// MultiLineString GeoJSON.
List<List<LatLng>> segmentsOf(Map<String, dynamic> geoJson) {
  List<LatLng> line(dynamic coords) => (coords as List)
      .map((c) => LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()))
      .toList();

  final segments = <List<LatLng>>[];
  void visit(dynamic node) {
    if (node is! Map) return;
    final type = node['type'];
    if (type == 'LineString') {
      segments.add(line(node['coordinates']));
    } else if (type == 'MultiLineString') {
      for (final c in node['coordinates'] as List) {
        segments.add(line(c));
      }
    } else if (type == 'Feature') {
      visit(node['geometry']);
    } else if (type == 'FeatureCollection') {
      for (final f in node['features'] as List) {
        visit(f);
      }
    }
  }

  visit(geoJson);
  return segments;
}

void main() {
  group('scanlineIntervals', () {
    test('a square gives one interval across it', () {
      const square = [
        LatLng(0, 0),
        LatLng(0, 10),
        LatLng(10, 10),
        LatLng(10, 0),
      ];
      final intervals =
          RecommendedPathService.scanlineIntervals(5, [square]);
      expect(intervals, hasLength(1));
      expect(intervals.first[0], closeTo(0, 1e-9));
      expect(intervals.first[1], closeTo(10, 1e-9));
    });

    test('a hole splits the row in two', () {
      const outer = [
        LatLng(0, 0),
        LatLng(0, 10),
        LatLng(10, 10),
        LatLng(10, 0),
      ];
      const hole = [
        LatLng(4, 4),
        LatLng(4, 6),
        LatLng(6, 6),
        LatLng(6, 4),
      ];
      final intervals =
          RecommendedPathService.scanlineIntervals(5, [outer, hole]);
      expect(intervals, hasLength(2));
      expect(intervals[0][1], closeTo(4, 1e-9));
      expect(intervals[1][0], closeTo(6, 1e-9));
    });

    test('a row outside the shape has no intervals', () {
      const square = [
        LatLng(0, 0),
        LatLng(0, 10),
        LatLng(10, 10),
        LatLng(10, 0),
      ];
      expect(RecommendedPathService.scanlineIntervals(20, [square]), isEmpty);
    });
  });

  group('subtractIntervals', () {
    test('cuts a hole out of the middle', () {
      final result = RecommendedPathService.subtractIntervals(
        [
          [0, 10]
        ],
        [
          [3, 4]
        ],
      );
      expect(result, [
        [0, 3],
        [4, 10],
      ]);
    });

    test('a cut that covers everything leaves nothing', () {
      final result = RecommendedPathService.subtractIntervals(
        [
          [2, 5]
        ],
        [
          [0, 10]
        ],
      );
      expect(result, isEmpty);
    });

    test('cuts that miss leave the interval alone', () {
      final result = RecommendedPathService.subtractIntervals(
        [
          [2, 5]
        ],
        [
          [6, 8]
        ],
      );
      expect(result, [
        [2, 5]
      ]);
    });
  });

  group('generate', () {
    // About 60 m x 40 m near Atlanta.
    const lat0 = 34.0;
    const lng0 = -84.0;
    final dLat = 40 / GeoPolygonMath.metersPerDegreeLat(lat0);
    final dLng = 60 / GeoPolygonMath.metersPerDegreeLng(lat0);
    final boundaryPoints = [
      const LatLng(lat0, lng0),
      LatLng(lat0, lng0 + dLng),
      LatLng(lat0 + dLat, lng0 + dLng),
      LatLng(lat0 + dLat, lng0),
    ];
    final zonePoints = [
      LatLng(lat0 + dLat * 0.4, lng0 + dLng * 0.4),
      LatLng(lat0 + dLat * 0.4, lng0 + dLng * 0.6),
      LatLng(lat0 + dLat * 0.6, lng0 + dLng * 0.6),
      LatLng(lat0 + dLat * 0.6, lng0 + dLng * 0.4),
    ];

    test('makes rows that stay inside the boundary and skip the zone', () {
      final result = RecommendedPathService().generate(
        boundaryGeoJson: {
          'type': 'Polygon',
          'coordinates': [ring(boundaryPoints)],
        },
        exclusionZones: [
          {
            'polygon': {
              'type': 'Polygon',
              'coordinates': [ring(zonePoints)],
            },
            'zone_type': 'exclusion_zone',
          }
        ],
        swathWidthFeet: 15,
      );

      final segments = segmentsOf(result.geoJson);
      expect(segments, isNotEmpty);

      for (final segment in segments) {
        for (var i = 0; i < segment.length - 1; i++) {
          final a = segment[i];
          final b = segment[i + 1];
          for (var k = 1; k < 20; k++) {
            final t = k / 20;
            final probe = LatLng(
              a.latitude + (b.latitude - a.latitude) * t,
              a.longitude + (b.longitude - a.longitude) * t,
            );
            expect(GeoPolygonMath.pointInRing(probe, zonePoints), isFalse,
                reason: 'path point $probe is inside the exclusion zone');
            expect(GeoPolygonMath.pointInRing(probe, boundaryPoints), isTrue,
                reason: 'path point $probe is outside the boundary');
          }
        }
      }
    });

    test('throws a friendly error when there is no boundary polygon', () {
      expect(
        () => RecommendedPathService().generate(
          boundaryGeoJson: {'type': 'Point', 'coordinates': [-84, 34]},
          exclusionZones: const [],
          swathWidthFeet: 15,
        ),
        throwsA(isA<RecommendedPathException>()),
      );
    });
  });
}
