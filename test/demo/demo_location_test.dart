import 'dart:async';

import 'package:covertrack/demo/demo_fields.dart';
import 'package:covertrack/demo/demo_location.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoRealGps extends GeolocatorPlatform {}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('the simulated walk moves along the yard in steps the app accepts',
      () async {
    final yard = DemoField.around(const LatLng(39.9526, -75.1652));
    final loc = DemoLocationPlatform(
      real: _NoRealGps(),
      homeField: yard,
      realLocationAllowed: false,
      userId: 'u',
    );
    expect(await loc.checkPermission(), LocationPermission.whileInUse);

    final fixes = <Position>[];
    final sub = loc.getPositionStream().listen(fixes.add);
    await Future<void>.delayed(const Duration(milliseconds: 3200));
    await sub.cancel();

    expect(fixes.length, greaterThanOrEqualTo(8));
    for (var i = 1; i < fixes.length; i++) {
      final d = Geolocator.distanceBetween(fixes[i - 1].latitude,
          fixes[i - 1].longitude, fixes[i].latitude, fixes[i].longitude);
      // The tracking screen drops jumps over 10 m and ignores moves under
      // its noise floor, so each step has to land in between.
      expect(d, inInclusiveRange(1.5, 10.0));
    }
    expect(fixes.first.accuracy, lessThanOrEqualTo(4.5));

    // The walk picks up where it left off on the next listen.
    final resumed = await loc.getCurrentPosition();
    final gap = Geolocator.distanceBetween(fixes.last.latitude,
        fixes.last.longitude, resumed.latitude, resumed.longitude);
    expect(gap, lessThan(10));
  });
}
