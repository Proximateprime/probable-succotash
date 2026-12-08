import 'package:covertrack/demo/demo_backend.dart';
import 'package:covertrack/demo/demo_fields.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

void main() {
  const center = LatLng(39.9526, -75.1652);

  DemoSupabaseService build({void Function(DemoField?)? onJob}) =>
      DemoSupabaseService(
        yourSpot: DemoField.around(center),
        onJobStarted: onJob,
      );

  test('starts signed in with two sample properties and one finished job',
      () async {
    final demo = build();
    expect(demo.isAuthenticated, isTrue);

    final profile = await demo.fetchCurrentUserProfile();
    expect(profile, isNotNull);
    expect(profile!.getMaxMaps(), -1, reason: 'demo account has no map cap');

    final props =
        await demo.fetchUserProperties(demo.currentUserId!, userRole: 'x');
    expect(props.map((p) => p.name),
        ['Your spot (demo yard)', 'Park lawn (sample)']);

    final now = DateTime.now();
    final sessions = await demo.fetchUserSessions(
      demo.currentUserId!,
      dateFrom: now.subtract(const Duration(days: 30)),
      dateTo: now,
    );
    expect(sessions, hasLength(1));
    expect(sessions.single.paths, isNotEmpty);
    expect((await demo.checkCurrentUserMapLimit()).allowed, isTrue);
  });

  test('a new job tells the walk which field it is on', () async {
    DemoField? walked;
    final demo = build(onJob: (f) => walked = f);
    final props =
        await demo.fetchUserProperties(demo.currentUserId!, userRole: 'x');
    final yard = props.first;

    final id = await demo.createTrackingSession(
      propertyId: yard.id,
      userId: demo.currentUserId!,
    );
    expect(walked, isNotNull);
    expect(walked!.boundary.length, greaterThanOrEqualTo(3));
    expect(walked!.exclusions, hasLength(1));
    expect(walked!.center.latitude, closeTo(center.latitude, 0.001));

    await demo.completeTrackingSession(sessionId: id, coveragePercent: 88);
    final s = await demo.fetchTrackingSession(id);
    expect(s!.coveragePercent, 88);
  });

  test('properties can be added, edited and removed in memory', () async {
    final demo = build();
    final id = await demo.createProperty(
      name: 'Back lot',
      ownerId: demo.currentUserId!,
    );
    await demo.updateProperty(id, {'notes': 'gate code is on the truck'});
    expect((await demo.fetchProperty(id))!.notes, 'gate code is on the truck');
    await demo.deleteProperty(id);
    expect(await demo.fetchProperty(id), isNull);
  });
}
