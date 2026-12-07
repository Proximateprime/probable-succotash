import 'package:covertrack/screens/setup_boundary_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

// Made-up square yard. Edge i runs from ring[i] to ring[i + 1].
const _sw = LatLng(40.0, -80.0);
const _se = LatLng(40.0, -79.999);
const _ne = LatLng(40.001, -79.999);
const _nw = LatLng(40.001, -80.0);
const _ring = [_sw, _se, _ne, _nw];

// Two points on the south edge (edge 0), the first nearer its start.
const _nearStart = LatLng(40.0, -79.9998);
const _nearEnd = LatLng(40.0, -79.9992);

void main() {
  group('boundaryArcBetween', () {
    test('same edge, target ahead: forward is direct, backward goes round',
        () {
      final forward = boundaryArcBetween(
        _ring,
        _nearStart,
        0,
        _nearEnd,
        0,
        forward: true,
      );
      final backward = boundaryArcBetween(
        _ring,
        _nearStart,
        0,
        _nearEnd,
        0,
        forward: false,
      );

      expect(forward, [_nearStart, _nearEnd]);
      expect(backward, [_nearStart, _sw, _nw, _ne, _se, _nearEnd]);
    });

    test('same edge, target behind: forward goes round, backward is direct',
        () {
      final forward = boundaryArcBetween(
        _ring,
        _nearEnd,
        0,
        _nearStart,
        0,
        forward: true,
      );
      final backward = boundaryArcBetween(
        _ring,
        _nearEnd,
        0,
        _nearStart,
        0,
        forward: false,
      );

      expect(forward, [_nearEnd, _se, _ne, _nw, _sw, _nearStart]);
      expect(backward, [_nearEnd, _nearStart]);
    });

    test('different edges still walk the shorter vertex runs', () {
      const onNorth = LatLng(40.001, -79.9995);

      final forward = boundaryArcBetween(
        _ring,
        _nearStart,
        0,
        onNorth,
        2,
        forward: true,
      );
      final backward = boundaryArcBetween(
        _ring,
        _nearStart,
        0,
        onNorth,
        2,
        forward: false,
      );

      expect(forward, [_nearStart, _se, _ne, onNorth]);
      expect(backward, [_nearStart, _sw, _nw, onNorth]);
    });
  });
}
