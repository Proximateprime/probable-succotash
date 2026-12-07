import 'package:covertrack/models/property_model.dart';
import 'package:flutter_test/flutter_test.dart';

Property baseProperty() => Property(
      id: 'p1',
      name: 'Front lawn',
      address: '1 Main St',
      notes: 'Gate code at office',
      ownerId: 'owner-1',
      assignedTo: const ['w1'],
      recommendedPath: const {'type': 'LineString', 'coordinates': []},
      frequencyDays: 30,
      createdAt: DateTime(2026, 1, 1),
    );

void main() {
  group('Property.copyWith', () {
    test('keeps fields that are not passed', () {
      final copy = baseProperty().copyWith(name: 'Back lawn');
      expect(copy.name, 'Back lawn');
      expect(copy.id, 'p1');
      expect(copy.ownerId, 'owner-1');
      expect(copy.address, '1 Main St');
      expect(copy.notes, 'Gate code at office');
      expect(copy.assignedTo, ['w1']);
      expect(copy.recommendedPath, isNotNull);
      expect(copy.frequencyDays, 30);
      expect(copy.createdAt, DateTime(2026, 1, 1));
    });

    test('passing null clears a nullable field', () {
      final copy =
          baseProperty().copyWith(recommendedPath: null, notes: null);
      expect(copy.recommendedPath, isNull);
      expect(copy.notes, isNull);
      expect(copy.address, '1 Main St');
    });

    test('replaces lists and maps', () {
      final zones = [
        <String, dynamic>{'zone_type': 'exclusion_zone'}
      ];
      final copy = baseProperty().copyWith(
        assignedTo: const ['w2', 'w3'],
        exclusionZones: zones,
      );
      expect(copy.assignedTo, ['w2', 'w3']);
      expect(copy.exclusionZones, zones);
    });
  });

  group('Property.hasDrawableArea', () {
    test('false with no map and no boundary', () {
      expect(baseProperty().hasDrawableArea(), isFalse);
    });

    test('true with only an outer boundary', () {
      final p = baseProperty().copyWith(outerBoundary: <String, dynamic>{
        'type': 'Polygon',
        'coordinates': [
          [
            [-84.0, 34.0],
            [-84.001, 34.0],
            [-84.001, 34.001],
            [-84.0, 34.0],
          ]
        ],
      });
      expect(p.hasOuterBoundary(), isTrue);
      expect(p.hasDrawableArea(), isTrue);
    });

    test('an empty boundary does not count', () {
      final p = baseProperty().copyWith(outerBoundary: <String, dynamic>{
        'type': 'Polygon',
        'coordinates': <dynamic>[],
      });
      expect(p.hasOuterBoundary(), isFalse);
      expect(p.hasDrawableArea(), isFalse);
    });

    test('true with only map data', () {
      final p = baseProperty()
          .copyWith(mapGeojson: <String, dynamic>{'type': 'FeatureCollection'});
      expect(p.hasDrawableArea(), isTrue);
    });
  });

  test('resolvedOuterBoundaryBufferFeet reads the GeoJSON properties', () {
    final p = baseProperty().copyWith(outerBoundary: <String, dynamic>{
      'type': 'Polygon',
      'coordinates': <dynamic>[],
      'properties': {'buffer_feet': 6},
    });
    expect(p.resolvedOuterBoundaryBufferFeet, 6.0);
    expect(baseProperty().resolvedOuterBoundaryBufferFeet, 0.0);
  });
}
