import 'package:covertrack/models/exclusion_zone_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

void main() {
  group('ExclusionZone.fromGeoJSON', () {
    test('accepts whole-number coordinates', () {
      final zone = ExclusionZone.fromGeoJSON({
        'type': 'Polygon',
        'coordinates': [
          [
            [-84, 34],
            [-83, 34],
            [-83, 35],
            [-84, 34],
          ]
        ],
      });
      expect(zone.vertices, hasLength(4));
      expect(zone.vertices.first, const LatLng(34, -84));
    });

    test('does not throw on empty or malformed coordinates', () {
      expect(
        () => ExclusionZone.fromGeoJSON({'type': 'Polygon', 'coordinates': []}),
        returnsNormally,
      );
      expect(
        () => ExclusionZone.fromGeoJSON({
          'type': 'Polygon',
          'coordinates': [
            ['a', 'b'],
          ],
        }),
        returnsNormally,
      );
      expect(
        ExclusionZone.fromGeoJSON({'coordinates': 'oops'}).vertices,
        isEmpty,
      );
    });

    test('reads a storage map with polygon, type, label, color and note', () {
      final zone = ExclusionZone.fromGeoJSON({
        'polygon': {
          'type': 'Polygon',
          'coordinates': [
            [
              [-84.0, 34.0],
              [-84.001, 34.0],
              [-84.001, 34.001],
              [-84.0, 34.0],
            ]
          ],
        },
        'zone_type': 'septic_field',
        'label': 'Septic',
        'color': '#8D6E63',
        'note': 'Soft ground',
      });
      expect(zone.vertices, hasLength(4));
      expect(zone.zoneType, 'septic_field');
      expect(zone.label, 'Septic');
      expect(zone.color, '#8D6E63');
      expect(zone.notes, 'Soft ground');
    });

    test('reads fields from GeoJSON properties too', () {
      final zone = ExclusionZone.fromGeoJSON({
        'type': 'Polygon',
        'coordinates': [
          [
            [-84.0, 34.0],
            [-84.001, 34.0],
            [-84.001, 34.001],
          ]
        ],
        'properties': {'label': 'Bee hive', 'note': 'Keep away'},
      });
      expect(zone.label, 'Bee hive');
      expect(zone.notes, 'Keep away');
    });
  });

  group('ExclusionZone.tryFromGeoJSON', () {
    test('returns null for fewer than 3 vertices', () {
      expect(
        ExclusionZone.tryFromGeoJSON({
          'type': 'Polygon',
          'coordinates': [
            [
              [-84.0, 34.0],
              [-84.001, 34.0],
            ]
          ],
        }),
        isNull,
      );
    });

    test('returns a zone for a real polygon', () {
      final zone = ExclusionZone.tryFromGeoJSON(
        {
          'type': 'Polygon',
          'coordinates': [
            [
              [-84.0, 34.0],
              [-84.001, 34.0],
              [-84.001, 34.001],
            ]
          ],
        },
        id: 'z1',
      );
      expect(zone, isNotNull);
      expect(zone!.id, 'z1');
    });
  });

  group('ExclusionZone.toStorageMap', () {
    ExclusionZone sample({String? zoneType}) => ExclusionZone(
          id: 'a',
          vertices: const [
            LatLng(34, -84),
            LatLng(34, -84.001),
            LatLng(34.001, -84.001),
          ],
          createdAt: DateTime(2026, 1, 1),
          notes: '  Pond edge ',
          zoneType: zoneType,
          label: 'Pond',
          color: '#1E88E5',
        );

    test('keeps its own type over the default', () {
      final map = sample(zoneType: 'septic_field')
          .toStorageMap(zoneType: 'exclusion_zone');
      expect(map['zone_type'], 'septic_field');
    });

    test('falls back to exclusion_zone and carries label, color, note', () {
      final map = sample().toStorageMap();
      expect(map['zone_type'], 'exclusion_zone');
      expect(map['label'], 'Pond');
      expect(map['color'], '#1E88E5');
      expect(map['note'], 'Pond edge');
      final polygon = map['polygon'] as Map<String, dynamic>;
      final ring = (polygon['coordinates'] as List).first as List;
      expect(ring.first, [-84.0, 34.0]);
    });

    test('round-trips through fromGeoJSON', () {
      final zone = ExclusionZone.fromGeoJSON(sample().toStorageMap());
      expect(zone.vertices, hasLength(3));
      expect(zone.label, 'Pond');
      expect(zone.zoneType, 'exclusion_zone');
    });
  });

  test('fromJson skips vertices that are not numbers', () {
    final zone = ExclusionZone.fromJson({
      'id': 'x',
      'vertices': [
        {'lat': 34, 'lon': -84},
        {'lat': 'bad', 'lon': -84},
        'nope',
      ],
      'created_at': 'not a date',
    });
    expect(zone.vertices, hasLength(1));
    expect(zone.id, 'x');
  });
}
