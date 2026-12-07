import 'package:covertrack/models/session_model.dart';
import 'package:covertrack/services/map_service.dart';
import 'package:covertrack/utils/coverage_geometry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('TrackingPath segmentStart', () {
    test('round-trips through json when true', () {
      final original = TrackingPath(
        latitude: 40.0,
        longitude: -75.0,
        accuracy: 3.5,
        timestamp: DateTime.utc(2024, 6, 1, 12),
        segmentStart: true,
      );

      final json = original.toJson();
      expect(json['segment_start'], isTrue);

      final restored = TrackingPath.fromJson(json);
      expect(restored.segmentStart, isTrue);
      expect(restored.latitude, original.latitude);
      expect(restored.longitude, original.longitude);
      expect(restored.accuracy, original.accuracy);
      expect(restored.timestamp, original.timestamp);
    });

    test('is left out of json when false', () {
      final point = TrackingPath(
        latitude: 40.0,
        longitude: -75.0,
        timestamp: DateTime.utc(2024, 6, 1),
      );

      expect(point.segmentStart, isFalse);
      expect(point.toJson().containsKey('segment_start'), isFalse);
    });

    test('reads older json without the field as false', () {
      final restored = TrackingPath.fromJson({
        'latitude': 40.0,
        'longitude': -75.0,
        'accuracy': null,
        'timestamp': '2024-06-01T00:00:00.000Z',
      });

      expect(restored.segmentStart, isFalse);
      expect(restored.accuracy, isNull);
    });
  });

  group('distance with gaps', () {
    const a = GeoPoint(40.0, -75.0);
    const b = GeoPoint(40.0, -74.999);
    const c = GeoPoint(40.001, -74.999);

    test('matches pathDistanceMiles when there are no gaps', () {
      expect(
        pathDistanceMilesWithGaps(const [a, b, c], const <int>{}),
        pathDistanceMiles(const [a, b, c]),
      );
    });

    test('skips the hop into a gap start', () {
      final withGap = pathDistanceMilesWithGaps(const [a, b, c], const {2});
      expect(withGap, pathDistanceMiles(const [a, b]));
    });

    test('is zero for fewer than two points', () {
      expect(pathDistanceMilesWithGaps(const [], const <int>{}), 0);
      expect(pathDistanceMilesWithGaps(const [a], const {0}), 0);
    });

    test('MapService leaves out bridges into segment starts', () {
      final service = MapService();
      final time = DateTime.utc(2024, 6, 1);
      final paths = [
        TrackingPath(latitude: a.latitude, longitude: a.longitude, timestamp: time),
        TrackingPath(latitude: b.latitude, longitude: b.longitude, timestamp: time),
        TrackingPath(
          latitude: c.latitude,
          longitude: c.longitude,
          timestamp: time,
          segmentStart: true,
        ),
      ];

      expect(
        service.calculateDistanceMiles(paths),
        pathDistanceMiles(const [a, b]),
      );
    });
  });
}
