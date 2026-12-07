import 'dart:math' as math;
import 'dart:typed_data';

import 'coverage_geometry.dart';

/// How much ground a job really covered.
///
/// Distance × swath counts the same strip again on every pass, so it can show
/// 100% while parts of a lawn were never sprayed. This works on a fine grid
/// instead: every grid cell within half a swath of the driven path counts
/// once, however many times it was passed.
class CoverageEstimate {
  const CoverageEstimate({
    required this.sweptAreaSqMeters,
    required this.coveredTargetSqMeters,
    required this.targetAreaSqMeters,
  });

  static const empty = CoverageEstimate(
    sweptAreaSqMeters: 0,
    coveredTargetSqMeters: 0,
    targetAreaSqMeters: 0,
  );

  /// Ground under the swath, each spot counted once, inside or outside the
  /// target area.
  final double sweptAreaSqMeters;

  /// Part of the target area that is under the swath.
  final double coveredTargetSqMeters;

  /// Size of the target area (the lawn, zone or boundary, minus exclusions).
  final double targetAreaSqMeters;

  /// Share of the target area covered, 0 to 100.
  double get coveragePercent {
    if (targetAreaSqMeters <= 0) return 0;
    return (coveredTargetSqMeters / targetAreaSqMeters * 100)
        .clamp(0.0, 100.0)
        .toDouble();
  }
}

const double _earthRadiusMeters = 6378137.0;

/// Works out the ground covered by a swath of [swathWidthMeters] along
/// [points].
///
/// The hop into every index in [gapStarts] (a pause or GPS gap) is not
/// sprayed. [sprayedRings] are extra sprayed shapes, such as the fan a hose
/// or spot sprayer reaches from each spot; overlapping shapes count once
/// too. [targetRings] are the areas to cover (a point inside any of them
/// counts); [excludedRings] are cut out of them. With no target rings only
/// [CoverageEstimate.sweptAreaSqMeters] is filled in.
///
/// The grid is about 0.25 m square on small jobs and grows on large ones so
/// it never needs more than about [maxCells] cells per layer; the result is
/// accurate to a percent or so either way.
CoverageEstimate estimateCoverage({
  required List<GeoPoint> points,
  Set<int> gapStarts = const {},
  required double swathWidthMeters,
  List<List<GeoPoint>> sprayedRings = const [],
  List<List<GeoPoint>> targetRings = const [],
  List<List<GeoPoint>> excludedRings = const [],
  int maxCells = 400000,
}) {
  final targets = targetRings.where((r) => r.length >= 3).toList();
  final exclusions = excludedRings.where((r) => r.length >= 3).toList();
  final halfWidth = math.max(0.25, swathWidthMeters / 2);

  final sprayedShapes = sprayedRings.where((r) => r.length >= 3).toList();
  if (points.isEmpty && targets.isEmpty && sprayedShapes.isEmpty) {
    return CoverageEstimate.empty;
  }

  // Local flat projection around a fixed origin, in meters.
  final origin = targets.isNotEmpty
      ? targets.first.first
      : (points.isNotEmpty ? points.first : sprayedShapes.first.first);
  final cosLat = math.cos(origin.latitude * math.pi / 180).abs();
  double toX(GeoPoint p) =>
      (p.longitude - origin.longitude) * math.pi / 180 * _earthRadiusMeters *
      math.max(1e-6, cosLat);
  double toY(GeoPoint p) =>
      (p.latitude - origin.latitude) * math.pi / 180 * _earthRadiusMeters;

  // Sprayed stretches, as pairs of projected points.
  final segments = <_Segment>[];
  var sweptEstimate = 0.0;
  for (var i = 1; i < points.length; i++) {
    if (gapStarts.contains(i)) continue;
    final a = points[i - 1];
    final b = points[i];
    final seg = _Segment(toX(a), toY(a), toX(b), toY(b));
    segments.add(seg);
    sweptEstimate += seg.length * 2 * halfWidth;
  }
  if (segments.isNotEmpty) {
    sweptEstimate += math.pi * halfWidth * halfWidth;
  }

  // Projected target and exclusion rings, and the target's bounding box.
  List<List<double>> project(List<GeoPoint> ring) => [
        for (final p in ring) [toX(p), toY(p)],
      ];
  final sprayedXY = sprayedShapes.map(project).toList();
  for (final ring in sprayedXY) {
    sweptEstimate += _shoelace(ring).abs();
  }
  final targetXY = targets.map(project).toList();
  final exclusionXY = exclusions.map(project).toList();

  var minX = double.infinity, minY = double.infinity;
  var maxX = -double.infinity, maxY = -double.infinity;
  for (final ring in targetXY) {
    for (final p in ring) {
      minX = math.min(minX, p[0]);
      maxX = math.max(maxX, p[0]);
      minY = math.min(minY, p[1]);
      maxY = math.max(maxY, p[1]);
    }
  }
  final targetBoxArea =
      targetXY.isEmpty ? 0.0 : (maxX - minX) * (maxY - minY);

  // Cell size: fine on small jobs, coarser so big jobs stay quick.
  final cell = [
    0.25,
    math.sqrt(targetBoxArea / maxCells),
    math.sqrt(sweptEstimate / maxCells),
  ].reduce(math.max);
  final cellArea = cell * cell;

  // Swept cells, stored sparsely so a long drive off the property costs
  // nothing extra.
  final swept = <int>{};
  for (final seg in segments) {
    _markCapsule(seg, halfWidth, cell, swept);
  }
  for (final ring in sprayedXY) {
    _markRing(ring, cell, swept);
  }

  if (targetXY.isEmpty) {
    return CoverageEstimate(
      sweptAreaSqMeters: swept.length * cellArea,
      coveredTargetSqMeters: 0,
      targetAreaSqMeters: 0,
    );
  }

  // Target mask over the target's bounding box.
  final ix0 = (minX / cell).floor();
  final iy0 = (minY / cell).floor();
  final ix1 = (maxX / cell).ceil();
  final iy1 = (maxY / cell).ceil();
  final width = ix1 - ix0 + 1;
  final height = iy1 - iy0 + 1;
  final mask = Uint8List(width * height);
  for (final ring in targetXY) {
    _fillRing(ring, cell, ix0, iy0, width, height, mask, 1);
  }
  for (final ring in exclusionXY) {
    _fillRing(ring, cell, ix0, iy0, width, height, mask, 0);
  }

  var targetCells = 0;
  for (final v in mask) {
    if (v == 1) targetCells++;
  }

  var coveredCells = 0;
  for (final key in swept) {
    final ix = _keyX(key) - ix0;
    final iy = _keyY(key) - iy0;
    if (ix < 0 || iy < 0 || ix >= width || iy >= height) continue;
    if (mask[iy * width + ix] == 1) coveredCells++;
  }

  return CoverageEstimate(
    sweptAreaSqMeters: swept.length * cellArea,
    coveredTargetSqMeters: coveredCells * cellArea,
    targetAreaSqMeters: targetCells * cellArea,
  );
}

class _Segment {
  _Segment(this.ax, this.ay, this.bx, this.by)
      : length = math.sqrt((bx - ax) * (bx - ax) + (by - ay) * (by - ay));

  final double ax, ay, bx, by, length;
}

// Cell indices packed into one int. Offsets keep them positive; 2^25 cells of
// at least 0.25 m reaches over 8,000 km, and the key stays under 2^52 so it
// is exact on the web too.
const int _offset = 1 << 25;
const int _span = 1 << 26;
int _key(int ix, int iy) => (ix + _offset) * _span + (iy + _offset);
int _keyX(int key) => key ~/ _span - _offset;
int _keyY(int key) => key % _span - _offset;

/// Marks every cell whose centre is within [r] of the segment.
void _markCapsule(_Segment s, double r, double cell, Set<int> out) {
  final lowY = math.min(s.ay, s.by) - r;
  final highY = math.max(s.ay, s.by) + r;
  final jStart = (lowY / cell - 0.5).ceil();
  final jEnd = (highY / cell - 0.5).floor();

  // Corners of the band around the segment (empty when it has no length).
  List<List<double>>? band;
  if (s.length > 1e-9) {
    final nx = -(s.by - s.ay) / s.length * r;
    final ny = (s.bx - s.ax) / s.length * r;
    band = [
      [s.ax + nx, s.ay + ny],
      [s.bx + nx, s.by + ny],
      [s.bx - nx, s.by - ny],
      [s.ax - nx, s.ay - ny],
    ];
  }

  for (var j = jStart; j <= jEnd; j++) {
    final y = (j + 0.5) * cell;
    var lo = double.infinity;
    var hi = -double.infinity;

    // The two round ends.
    for (final c in [
      [s.ax, s.ay],
      [s.bx, s.by],
    ]) {
      final dy = y - c[1];
      if (dy.abs() <= r) {
        final h = math.sqrt(r * r - dy * dy);
        lo = math.min(lo, c[0] - h);
        hi = math.max(hi, c[0] + h);
      }
    }

    // The straight band between them.
    if (band != null) {
      for (var k = 0; k < 4; k++) {
        final p = band[k];
        final q = band[(k + 1) % 4];
        if ((p[1] <= y && q[1] >= y) || (q[1] <= y && p[1] >= y)) {
          final dy = q[1] - p[1];
          final x = dy.abs() < 1e-12
              ? null
              : p[0] + (y - p[1]) / dy * (q[0] - p[0]);
          if (x != null) {
            lo = math.min(lo, x);
            hi = math.max(hi, x);
          } else {
            lo = math.min(lo, math.min(p[0], q[0]));
            hi = math.max(hi, math.max(p[0], q[0]));
          }
        }
      }
    }

    if (lo > hi) continue;
    final iStart = (lo / cell - 0.5).ceil();
    final iEnd = (hi / cell - 0.5).floor();
    for (var i = iStart; i <= iEnd; i++) {
      out.add(_key(i, j));
    }
  }
}

/// Sets [value] in [mask] for every cell whose centre is inside [ring]
/// (even-odd rule, so a ring that crosses itself still works).
void _fillRing(
  List<List<double>> ring,
  double cell,
  int ix0,
  int iy0,
  int width,
  int height,
  Uint8List mask,
  int value,
) {
  final n = ring.length;
  for (var row = 0; row < height; row++) {
    final y = (iy0 + row + 0.5) * cell;
    final xs = <double>[];
    for (var k = 0; k < n; k++) {
      final p = ring[k];
      final q = ring[(k + 1) % n];
      if ((p[1] > y) != (q[1] > y)) {
        xs.add(p[0] + (y - p[1]) / (q[1] - p[1]) * (q[0] - p[0]));
      }
    }
    if (xs.length < 2) continue;
    xs.sort();
    for (var k = 0; k + 1 < xs.length; k += 2) {
      final iStart = math.max(0, (xs[k] / cell - 0.5).ceil() - ix0);
      final iEnd = math.min(width - 1, (xs[k + 1] / cell - 0.5).floor() - ix0);
      for (var i = iStart; i <= iEnd; i++) {
        mask[row * width + i] = value;
      }
    }
  }
}

double _shoelace(List<List<double>> ring) {
  var sum = 0.0;
  for (var k = 0; k < ring.length; k++) {
    final p = ring[k];
    final q = ring[(k + 1) % ring.length];
    sum += p[0] * q[1] - q[0] * p[1];
  }
  return sum / 2;
}

/// Adds every cell whose centre is inside [ring] (even-odd rule) to [out].
void _markRing(List<List<double>> ring, double cell, Set<int> out) {
  var minY = double.infinity, maxY = -double.infinity;
  for (final p in ring) {
    minY = math.min(minY, p[1]);
    maxY = math.max(maxY, p[1]);
  }
  final jStart = (minY / cell - 0.5).ceil();
  final jEnd = (maxY / cell - 0.5).floor();
  final n = ring.length;
  for (var j = jStart; j <= jEnd; j++) {
    final y = (j + 0.5) * cell;
    final xs = <double>[];
    for (var k = 0; k < n; k++) {
      final p = ring[k];
      final q = ring[(k + 1) % n];
      if ((p[1] > y) != (q[1] > y)) {
        xs.add(p[0] + (y - p[1]) / (q[1] - p[1]) * (q[0] - p[0]));
      }
    }
    if (xs.length < 2) continue;
    xs.sort();
    for (var k = 0; k + 1 < xs.length; k += 2) {
      final iStart = (xs[k] / cell - 0.5).ceil();
      final iEnd = (xs[k + 1] / cell - 0.5).floor();
      for (var i = iStart; i <= iEnd; i++) {
        out.add(_key(i, j));
      }
    }
  }
}
