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
      expect(restored.timestamp.isAtSameMomentAs(original.timestamp), isTrue);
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

  group('UTC timestamps', () {
    test('TrackingPath writes UTC and reads back the same instant', () {
      final local = DateTime(2024, 6, 1, 8, 30);
      final json = TrackingPath(
        latitude: 40.0,
        longitude: -75.0,
        timestamp: local,
      ).toJson();

      expect((json['timestamp'] as String).endsWith('Z'), isTrue);
      final restored = TrackingPath.fromJson(json);
      expect(restored.timestamp.isUtc, isFalse);
      expect(restored.timestamp.isAtSameMomentAs(local), isTrue);
    });

    test('TrackingSession round-trips start, end and created times', () {
      final start = DateTime(2024, 6, 1, 8);
      final end = DateTime(2024, 6, 1, 9, 15);
      final session = TrackingSession(
        id: 's1',
        propertyId: 'p1',
        userId: 'u1',
        startTime: start,
        endTime: end,
        createdAt: start,
      );

      final json = session.toJson();
      expect((json['start_time'] as String).endsWith('Z'), isTrue);
      expect((json['end_time'] as String).endsWith('Z'), isTrue);
      expect((json['created_at'] as String).endsWith('Z'), isTrue);

      final restored = TrackingSession.fromJson(json);
      expect(restored.startTime.isUtc, isFalse);
      expect(restored.startTime.isAtSameMomentAs(start), isTrue);
      expect(restored.endTime!.isAtSameMomentAs(end), isTrue);
      expect(restored.createdAt.isAtSameMomentAs(start), isTrue);
    });

    test('a stored UTC string parses to the same instant in local time', () {
      final restored = TrackingSession.fromJson({
        'id': 's2',
        'property_id': 'p1',
        'user_id': 'u1',
        'start_time': '2024-06-01T12:00:00.000Z',
        'end_time': null,
        'created_at': '2024-06-01T12:00:00.000Z',
      });

      expect(restored.startTime.isUtc, isFalse);
      expect(
        restored.startTime.isAtSameMomentAs(DateTime.utc(2024, 6, 1, 12)),
        isTrue,
      );
      expect(restored.endTime, isNull);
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
