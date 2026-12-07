import 'dart:math' as math;

import 'package:covertrack/utils/coverage_area.dart';
import 'package:covertrack/utils/coverage_geometry.dart';
import 'package:flutter_test/flutter_test.dart';

// Made-up field near 40 N. Helpers turn meters east/north into coordinates.
const double _lat0 = 40.0;
const double _lng0 = -80.0;
const double _r = 6378137.0;
GeoPoint at(double east, double north) => GeoPoint(
      _lat0 + north / _r * 180 / math.pi,
      _lng0 + east / (_r * math.cos(_lat0 * math.pi / 180)) * 180 / math.pi,
    );

List<GeoPoint> square(double x0, double y0, double size) => [
      at(x0, y0),
      at(x0 + size, y0),
      at(x0 + size, y0 + size),
      at(x0, y0 + size),
      at(x0, y0),
    ];

/// Back-and-forth lanes across a field, [spacing] meters apart.
List<GeoPoint> lanes(int count, double spacing, double length,
    {double x0 = 0, double y0 = 0}) {
  final pts = <GeoPoint>[];
  for (var i = 0; i < count; i++) {
    final y = y0 + i * spacing;
    if (i.isEven) {
      pts..add(at(x0, y))..add(at(x0 + length, y));
    } else {
      pts..add(at(x0 + length, y))..add(at(x0, y));
    }
  }
  return pts;
}

void main() {
  test('one straight pass covers its length times the swath, plus round ends',
      () {
    final est = estimateCoverage(
      points: [at(0, 0), at(100, 0)],
      swathWidthMeters: 10,
    );
    final expected = 100 * 10 + math.pi * 25;
    expect(est.sweptAreaSqMeters, closeTo(expected, expected * 0.02));
  });

  test('driving the same strip twice does not count it twice', () {
    final once = estimateCoverage(
      points: [at(0, 0), at(100, 0)],
      swathWidthMeters: 10,
    );
    final twice = estimateCoverage(
      points: [at(0, 0), at(100, 0), at(0, 0), at(100, 0)],
      swathWidthMeters: 10,
    );
    expect(twice.sweptAreaSqMeters,
        closeTo(once.sweptAreaSqMeters, once.sweptAreaSqMeters * 0.01));
  });

  test('half-overlapping lanes cover about half what distance x swath says',
      () {
    // 6 lanes 5 m apart with a 10 m swath: the turns add a bit of travel.
    final pts = lanes(6, 5, 100);
    final est = estimateCoverage(points: pts, swathWidthMeters: 10);
    final distance = pathDistanceMiles(pts) * 1609.34;
    final distanceTimesSwath = distance * 10;
    // True ground: 100 m x (5 x 5 + 10) m strip plus rounded ends.
    expect(est.sweptAreaSqMeters, closeTo(3500 + 300, 200));
    expect(est.sweptAreaSqMeters / distanceTimesSwath, lessThan(0.65));
  });

  test('coverage percent is the share of the lawn actually under the swath',
      () {
    // A 100 x 100 m lawn; lanes 10 m apart with a 10 m swath cover the
    // bottom half exactly (y from -5 to 45, clipped at 0).
    final lawn = square(0, 0, 100);
    final est = estimateCoverage(
      points: lanes(5, 10, 100),
      swathWidthMeters: 10,
      targetRings: [lawn],
    );
    expect(est.targetAreaSqMeters, closeTo(10000, 100));
    expect(est.coveragePercent, closeTo(45, 1.5));
  });

  test('going over the same lanes again does not raise coverage', () {
    final lawn = square(0, 0, 100);
    final pts = lanes(5, 10, 100);
    final once = estimateCoverage(
        points: pts, swathWidthMeters: 10, targetRings: [lawn]);
    final thrice = estimateCoverage(
        points: [...pts, ...pts, ...pts],
        swathWidthMeters: 10,
        targetRings: [lawn]);
    expect(thrice.coveragePercent, closeTo(once.coveragePercent, 0.5));
  });

  test('exclusion zones are cut out of the lawn', () {
    final est = estimateCoverage(
      points: const [],
      swathWidthMeters: 10,
      targetRings: [square(0, 0, 100)],
      excludedRings: [square(20, 20, 30)],
    );
    expect(est.targetAreaSqMeters, closeTo(10000 - 900, 100));
  });

  test('the hop across a pause or GPS gap is not counted as sprayed', () {
    // Two short passes 50 m apart; the second starts a new segment.
    final pts = [at(0, 0), at(20, 0), at(0, 50), at(20, 50)];
    final withGap = estimateCoverage(
      points: pts,
      gapStarts: {2},
      swathWidthMeters: 4,
    );
    final pass = 20 * 4 + math.pi * 4;
    expect(withGap.sweptAreaSqMeters, closeTo(2 * pass, 2 * pass * 0.05));
  });

  test('a long drive off the property stays quick', () {
    final pts = [
      for (var i = 0; i <= 500; i++) at(i * 10.0, (i % 7) * 3.0),
    ];
    final watch = Stopwatch()..start();
    final est = estimateCoverage(
      points: pts,
      swathWidthMeters: 6,
      targetRings: [square(0, 0, 100)],
    );
    watch.stop();
    expect(est.sweptAreaSqMeters, greaterThan(0));
    expect(watch.elapsedMilliseconds, lessThan(3000));
  });

  test('no target means zero coverage, not a crash', () {
    final est = estimateCoverage(
      points: [at(0, 0), at(10, 0)],
      swathWidthMeters: 3,
    );
    expect(est.coveragePercent, 0);
    expect(est.targetAreaSqMeters, 0);
  });

  test('overlapping spray shapes (hose fans) count their ground once', () {
    final fan = square(0, 0, 10);
    final once = estimateCoverage(
      points: const [],
      swathWidthMeters: 1,
      sprayedRings: [fan],
      targetRings: [square(0, 0, 100)],
    );
    final repeated = estimateCoverage(
      points: const [],
      swathWidthMeters: 1,
      sprayedRings: [fan, fan, square(5, 0, 10)],
      targetRings: [square(0, 0, 100)],
    );
    expect(once.coveredTargetSqMeters, closeTo(100, 4));
    expect(once.coveragePercent, closeTo(1, 0.1));
    // Two 10 x 10 squares overlapping by half: 150 m2, not 300.
    expect(repeated.coveredTargetSqMeters, closeTo(150, 6));
  });
}
