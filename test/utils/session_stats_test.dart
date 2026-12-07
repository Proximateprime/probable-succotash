import 'package:covertrack/models/session_model.dart';
import 'package:covertrack/utils/session_stats.dart';
import 'package:flutter_test/flutter_test.dart';

TrackingSession _session(
  List<TrackingPath> paths, {
  double? swathFeet,
  DateTime? start,
  DateTime? end,
  int? activeSeconds,
}) {
  return TrackingSession(
    id: 's1',
    propertyId: 'p1',
    userId: 'u1',
    startTime: start ?? DateTime(2026, 5, 1, 9),
    endTime: end,
    paths: paths,
    swathWidthFeet: swathFeet,
    activeSeconds: activeSeconds,
    createdAt: DateTime(2026, 5, 1, 9),
  );
}

TrackingPath _pt(double lat, double lng, {bool gap = false}) => TrackingPath(
      latitude: lat,
      longitude: lng,
      accuracy: 3,
      timestamp: DateTime(2026, 5, 1, 9),
      segmentStart: gap,
    );

void main() {
  // 0.001 degrees of latitude is about 111 m.
  test('distance of a straight 111 m line', () {
    final s = _session([_pt(40.000, -80.0), _pt(40.001, -80.0)]);
    expect(SessionStats.distanceMiles(s) * 1609.344, closeTo(111.2, 1.0));
  });

  test('a gap marker skips the hop across a pause', () {
    final s = _session([
      _pt(40.000, -80.0),
      _pt(40.001, -80.0),
      _pt(40.010, -80.0, gap: true),
      _pt(40.011, -80.0),
    ]);
    expect(SessionStats.distanceMiles(s) * 1609.344, closeTo(222.4, 2.0));
  });

  test('acres use the job swath width', () {
    // 1609.344 m driven with a 10 ft (3.048 m) swath = 4905.3 m2 = 1.212 ac
    final paths = [_pt(40.0, -80.0), _pt(40.0 + 1609.344 / 111195.0, -80.0)];
    final s = _session(paths, swathFeet: 10);
    expect(SessionStats.acresTreated(s), closeTo(1.212, 0.01));
  });

  test('acres fall back to the default swath when none was saved', () {
    final paths = [_pt(40.0, -80.0), _pt(40.0 + 1609.344 / 111195.0, -80.0)];
    final withDefault = SessionStats.acresTreated(_session(paths));
    final with15 = SessionStats.acresTreated(_session(paths, swathFeet: 15));
    expect(withDefault, closeTo(with15, 1e-9));
  });

  test('unfinished jobs have no duration', () {
    expect(SessionStats.duration(_session(const [])), isNull);
    final done = _session(const [],
        start: DateTime(2026, 5, 1, 9), end: DateTime(2026, 5, 1, 10, 30));
    expect(SessionStats.duration(done), const Duration(minutes: 90));
  });

  test('duration is active time when the job saved it, so pauses are left out',
      () {
    // Out for 90 minutes, 30 of them paused for lunch.
    final done = _session(const [],
        start: DateTime(2026, 5, 1, 9),
        end: DateTime(2026, 5, 1, 10, 30),
        activeSeconds: 60 * 60);
    expect(SessionStats.duration(done), const Duration(minutes: 60));
  });

  test('last 7 days starts at midnight six days ago', () {
    final start =
        SessionStats.rangeStart(6, now: DateTime(2026, 5, 10, 15, 42));
    expect(start, DateTime(2026, 5, 4));
  });

  test('last 30 days starts at midnight even across a clock change', () {
    // US clocks go forward on 8 March 2026, inside this range.
    final start =
        SessionStats.rangeStart(29, now: DateTime(2026, 3, 15, 14, 30));
    expect(start, DateTime(2026, 2, 14));
    expect(start.hour, 0);
  });
}
