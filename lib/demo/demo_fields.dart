import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

/// Sample fields and a simulated spray route for the web demo.
///
/// All of it is made-up data. Nothing here talks to Supabase.

const double _metersPerDegLat = 111320.0;

/// A point in meters east (x) and north (y) of a local origin.
class LocalPoint {
  const LocalPoint(this.x, this.y);
  final double x;
  final double y;
}

/// Flat-earth projection around [origin]. Accurate to well under a meter
/// across a few hundred meters, which is all a field needs.
class LocalProjection {
  LocalProjection(this.origin)
      : _metersPerDegLng =
            _metersPerDegLat * math.cos(origin.latitude * math.pi / 180);

  final LatLng origin;
  final double _metersPerDegLng;

  LocalPoint toLocal(LatLng p) => LocalPoint(
        (p.longitude - origin.longitude) * _metersPerDegLng,
        (p.latitude - origin.latitude) * _metersPerDegLat,
      );

  LatLng toLatLng(LocalPoint p) => LatLng(
        origin.latitude + p.y / _metersPerDegLat,
        origin.longitude + p.x / _metersPerDegLng,
      );
}

bool pointInPolygon(LocalPoint p, List<LocalPoint> ring) {
  var inside = false;
  for (var i = 0, j = ring.length - 1; i < ring.length; j = i++) {
    final a = ring[i];
    final b = ring[j];
    if ((a.y > p.y) != (b.y > p.y) &&
        p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x) {
      inside = !inside;
    }
  }
  return inside;
}

double polygonAreaSqMeters(List<LocalPoint> ring) {
  var sum = 0.0;
  for (var i = 0, j = ring.length - 1; i < ring.length; j = i++) {
    sum += (ring[j].x * ring[i].y) - (ring[i].x * ring[j].y);
  }
  return sum.abs() / 2;
}

/// A field to spray: an outer boundary and no-spray zones inside it.
class DemoField {
  const DemoField({
    required this.name,
    required this.boundary,
    required this.exclusions,
  });

  final String name;
  final List<LatLng> boundary;
  final List<List<LatLng>> exclusions;

  LatLng get center {
    final lat = boundary.map((p) => p.latitude).reduce((a, b) => a + b) /
        boundary.length;
    final lng = boundary.map((p) => p.longitude).reduce((a, b) => a + b) /
        boundary.length;
    return LatLng(lat, lng);
  }

  /// A made-up yard of about 50 m by 36 m centered on [center], with a
  /// round flower bed marked no-spray. Used to put the demo where the
  /// visitor is.
  factory DemoField.around(LatLng center) {
    final proj = LocalProjection(center);
    const halfW = 25.0;
    const halfH = 18.0;
    const r = 5.0;
    final ring = <LatLng>[];
    // Rounded rectangle, corners as quarter circles.
    const corners = [
      (halfW - r, halfH - r, 0.0),
      (-(halfW - r), halfH - r, math.pi / 2),
      (-(halfW - r), -(halfH - r), math.pi),
      (halfW - r, -(halfH - r), 3 * math.pi / 2),
    ];
    for (final (cx, cy, start) in corners) {
      for (var k = 0; k <= 4; k++) {
        final a = start + (math.pi / 2) * k / 4;
        ring.add(proj.toLatLng(
          LocalPoint(cx + r * math.cos(a), cy + r * math.sin(a)),
        ));
      }
    }
    final bed = proj.toLatLng(const LocalPoint(12, 6));
    return DemoField(
      name: 'Your spot (demo yard)',
      boundary: ring,
      exclusions: [circleRing(bed, 4)],
    );
  }

  /// Sample job on a public park lawn, with the six ball-field infields as
  /// no-spray zones. Traced by hand from public aerial imagery; no client
  /// or customer data.
  static final DemoField sample = DemoField(
    name: 'Park lawn (sample)',
    boundary: const [
      LatLng(40.782533, -73.966506),
      LatLng(40.782460, -73.966016),
      LatLng(40.782247, -73.965596),
      LatLng(40.781913, -73.965339),
      LatLng(40.781547, -73.965284),
      LatLng(40.781147, -73.965339),
      LatLng(40.780760, -73.965518),
      LatLng(40.780433, -73.965821),
      LatLng(40.780207, -73.966233),
      LatLng(40.780173, -73.966700),
      LatLng(40.780300, -73.967112),
      LatLng(40.780560, -73.967454),
      LatLng(40.780913, -73.967633),
      LatLng(40.781280, -73.967672),
      LatLng(40.781667, -73.967579),
      LatLng(40.782067, -73.967346),
      LatLng(40.782367, -73.966996),
    ],
    exclusions: const [
      LatLng(40.782200, -73.966560),
      LatLng(40.781913, -73.965572),
      LatLng(40.781440, -73.967073),
      LatLng(40.781393, -73.965899),
      LatLng(40.780760, -73.967221),
      LatLng(40.780647, -73.966233),
    ].map((c) => circleRing(c, 16)).toList(),
  );
}

/// A closed-enough ring of [sides] points, [radiusMeters] around [center].
List<LatLng> circleRing(LatLng center, double radiusMeters, {int sides = 20}) {
  final proj = LocalProjection(center);
  return List.generate(sides, (i) {
    final a = 2 * math.pi * i / sides;
    return proj.toLatLng(
      LocalPoint(radiusMeters * math.cos(a), radiusMeters * math.sin(a)),
    );
  });
}

/// One recorded GPS fix along a job.
class TrackPoint {
  const TrackPoint(this.position, this.sprayOn, this.timeSeconds);
  final LatLng position;
  final bool sprayOn;
  final double timeSeconds;
}

/// Builds the simulated job: one perimeter pass, then back-and-forth stripes,
/// with a little GPS wobble, and the boom off over every no-spray zone.
class SprayJobPlan {
  SprayJobPlan._(this.points, this.lengthMeters);

  final List<TrackPoint> points;
  final double lengthMeters;

  double get durationSeconds => points.isEmpty ? 0 : points.last.timeSeconds;

  static const double speedMetersPerSecond = 2.2; // about 5 mph

  factory SprayJobPlan.build(
    DemoField field, {
    required double swathFeet,
    int seed = 7,
  }) {
    final proj = LocalProjection(field.center);
    final boundary = field.boundary.map(proj.toLocal).toList();
    final exclusions = field.exclusions
        .map((ring) => ring.map(proj.toLocal).toList())
        .toList();
    final swath = swathFeet * 0.3048;

    final route = <LocalPoint>[];

    // Perimeter pass, half a boom inside the edge.
    final perimeter = _shrinkRing(boundary, swath / 2);
    route.addAll(perimeter);
    route.add(perimeter.first);

    // Stripes north-south across what the perimeter pass left, slightly
    // overlapped the way an operator drives them.
    final inner = _shrinkRing(boundary, swath * 0.95);
    final minX = inner.map((p) => p.x).reduce(math.min);
    final maxX = inner.map((p) => p.x).reduce(math.max);
    final spacing = swath * 0.97;
    var northbound = true;
    for (var x = minX + swath / 2; x < maxX; x += spacing) {
      final span = _verticalSpan(inner, x);
      if (span == null) continue;
      final (y0, y1) = span;
      if (northbound) {
        route.add(LocalPoint(x, y0));
        route.add(LocalPoint(x, y1));
      } else {
        route.add(LocalPoint(x, y1));
        route.add(LocalPoint(x, y0));
      }
      northbound = !northbound;
    }

    // Walk the route at 1 m steps with a smooth sideways wobble.
    final rng = math.Random(seed);
    final out = <TrackPoint>[];
    var wobble = 0.0;
    var travelled = 0.0;
    for (var i = 0; i < route.length - 1; i++) {
      final a = route[i];
      final b = route[i + 1];
      final dx = b.x - a.x;
      final dy = b.y - a.y;
      final len = math.sqrt(dx * dx + dy * dy);
      if (len < 0.01) continue;
      final ux = dx / len;
      final uy = dy / len;
      final steps = math.max(1, len.round());
      for (var s = 0; s < steps; s++) {
        final t = s / steps;
        wobble =
            (wobble * 0.9 + (rng.nextDouble() - 0.5) * 0.16).clamp(-0.45, 0.45);
        final p = LocalPoint(
          a.x + dx * t - uy * wobble,
          a.y + dy * t + ux * wobble,
        );
        final sprayOn = !exclusions.any((ring) => pointInPolygon(p, ring));
        out.add(TrackPoint(
          proj.toLatLng(p),
          sprayOn,
          travelled / speedMetersPerSecond,
        ));
        travelled += len / steps;
      }
    }
    final last = route.last;
    out.add(TrackPoint(
      proj.toLatLng(last),
      !exclusions.any((ring) => pointInPolygon(last, ring)),
      travelled / speedMetersPerSecond,
    ));

    return SprayJobPlan._(out, travelled);
  }

  static List<LocalPoint> _shrinkRing(List<LocalPoint> ring, double meters) {
    final cx = ring.map((p) => p.x).reduce((a, b) => a + b) / ring.length;
    final cy = ring.map((p) => p.y).reduce((a, b) => a + b) / ring.length;
    return ring.map((p) {
      final dx = p.x - cx;
      final dy = p.y - cy;
      final d = math.sqrt(dx * dx + dy * dy);
      if (d <= meters) return LocalPoint(cx, cy);
      final scale = (d - meters) / d;
      return LocalPoint(cx + dx * scale, cy + dy * scale);
    }).toList();
  }

  static (double, double)? _verticalSpan(List<LocalPoint> ring, double x) {
    double? lo;
    double? hi;
    for (var i = 0, j = ring.length - 1; i < ring.length; j = i++) {
      final a = ring[j];
      final b = ring[i];
      if ((a.x <= x && b.x > x) || (b.x <= x && a.x > x)) {
        final y = a.y + (x - a.x) * (b.y - a.y) / (b.x - a.x);
        lo = lo == null ? y : math.min(lo, y);
        hi = hi == null ? y : math.max(hi, y);
      }
    }
    if (lo == null || hi == null || hi - lo < 1) return null;
    return (lo, hi);
  }
}
