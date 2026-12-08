import 'dart:io';

import 'package:covertrack/demo/demo_backend.dart';
import 'package:covertrack/demo/demo_fields.dart';
import 'package:covertrack/demo/demo_location.dart';
import 'package:covertrack/demo/demo_shell.dart';
import 'package:covertrack/main.dart';
import 'package:covertrack/services/network_status_service.dart';
import 'package:covertrack/services/offline_session_service.dart';
import 'package:covertrack/services/supabase_service.dart';
import 'package:covertrack/utils/local_storage_service.dart';
import 'package:covertrack/utils/map_tile_defaults.dart';
import 'package:covertrack/utils/theme_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../helpers/real_fonts.dart';

class _NoRealGps extends GeolocatorPlatform {}

const _shots = bool.fromEnvironment('DEMO_SHOTS');

Future<void> _loadFonts() async {
  const dir = '/opt/flutter/bin/cache/artifacts/material_fonts';
  if (!Directory(dir).existsSync()) return;
  final roboto = FontLoader('Roboto');
  for (final f in [
    'Roboto-Regular.ttf',
    'Roboto-Medium.ttf',
    'Roboto-Bold.ttf',
    'Roboto-Black.ttf'
  ]) {
    final file = File('$dir/$f');
    if (file.existsSync()) {
      roboto
          .addFont(Future.value(ByteData.view(file.readAsBytesSync().buffer)));
    }
  }
  await roboto.load();
  final icons = File('$dir/MaterialIcons-Regular.otf');
  if (icons.existsSync()) {
    final l = FontLoader('MaterialIcons')
      ..addFont(Future.value(ByteData.view(icons.readAsBytesSync().buffer)));
    await l.load();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // Pictures are only useful with readable text.
    if (_shots) await loadRealFonts();
    // Real network for the app's Google fonts, and a temp folder for Hive.
    HttpOverrides.global = null;
    final docs = Directory.systemTemp.createTempSync('demo_docs');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => docs.path,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity'),
      (call) async => ['wifi'],
    );
    // Plugins with no test stand-in: answer and stay quiet.
    for (final name in [
      'dev.fluttercommunity.plus/sensors/method',
      'dev.fluttercommunity.plus/connectivity_status',
      'dev.fluttercommunity.plus/sensors/magnetometer',
      'dev.fluttercommunity.plus/sensors/accelerometer',
      'dev.fluttercommunity.plus/sensors/user_accel',
      'dev.fluttercommunity.plus/sensors/gyroscope',
      'dev.fluttercommunity.plus/sensors/barometer',
      'dev.fluttercommunity.plus/wakelock_plus',
      'spraymap/raw_gnss_measurements',
      // Supabase listens for sign-in links; a test has no link handler.
      'com.llfbandit.app_links/messages',
      'com.llfbandit.app_links/events',
    ]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(name), (call) async => null);
    }
    SharedPreferences.setMockInitialValues({});
    await _loadFonts();
    try {
      await Supabase.initialize(
        url: 'https://example.supabase.co',
        anonKey: 'test-anon-key',
      );
    } catch (_) {}
  });

  /// The test font's letters are much wider than the app's real font, so
  /// a row of text that fits on a phone can overflow here, and map tiles
  /// can't load. Those are let through; anything else fails the test.
  void Function() ignoreTestEnvironmentNoise() {
    final original = FlutterError.onError;
    FlutterError.onError = (details) {
      if (details.exceptionAsString().contains('overflowed')) return;
      // Map tiles can't load in a test; the app shows a grey tile instead.
      if (details.library == 'image resource service') return;
      original?.call(details);
    };
    return () => FlutterError.onError = original;
  }

  Future<void> pumpDemo(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final yard = DemoField.around(const LatLng(39.9526, -75.1652));
    final location = DemoLocationPlatform(
      real: _NoRealGps(),
      homeField: yard,
      realLocationAllowed: true,
      userId: DemoSupabaseService.demoUserId,
    );
    GeolocatorPlatform.instance = location;
    NetworkStatusService.probeOverride = () async => true;
    // Tiles from a host the test can't reach fail fast and quietly.
    MapTileDefaults.satelliteOverride = 'https://127.0.0.1:9/{z}/{x}/{y}.png';
    SupabaseService.overrideInstance(
      DemoSupabaseService(yourSpot: yard, onJobStarted: location.startJobOn),
    );
    await LocalStorageService().initialize();
    await tester.runAsync(() => OfflineSessionService().initialize());
    final theme = ThemeController(LocalStorageService());
    await theme.initialize();

    await tester.pumpWidget(DemoShell(
      location: location,
      placedAtVisitor: true,
      app: CoverTrackApp(themeController: theme, initialRoute: '/home'),
    ));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> shot(WidgetTester tester, String name) async {
    if (!_shots) return;
    await expectLater(
        find.byType(DemoShell), matchesGoldenFile('shots/$name.png'));
  }

  testWidgets('desktop opens in phone view on the dashboard', (tester) async {
    final restore = ignoreTestEnvironmentNoise();
    await pumpDemo(tester, const Size(1440, 900));
    expect(find.text('Phone view'), findsOneWidget);
    expect(find.text('App view'), findsOneWidget);
    await shot(tester, 'desktop_tour');

    // Past the quick tour, the dashboard lists the sample properties.
    await tester.tap(find.text('Skip').first);
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.textContaining('Your spot'), findsWidgets);
    await shot(tester, 'desktop_phone');

    await tester.tap(find.text('App view'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await shot(tester, 'desktop_app');
    restore();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 5));
  });

  testWidgets('a phone opens straight on the app', (tester) async {
    final restore = ignoreTestEnvironmentNoise();
    await pumpDemo(tester, const Size(390, 844));
    expect(find.text('Phone view'), findsNothing);
    await shot(tester, 'phone_app');
    restore();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 5));
  });

  testWidgets('a job on the demo yard opens the live tracking map',
      (tester) async {
    final restore = ignoreTestEnvironmentNoise();
    await pumpDemo(tester, const Size(390, 844));
    Future<void> settle([int n = 15]) async {
      for (var i = 0; i < n; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    // The tutorial shows only on the first run in this test process.
    if (find.text('Skip').evaluate().isNotEmpty) {
      await tester.tap(find.text('Skip').first);
      await settle();
    }
    await shot(tester, 'flow_0_home');
    // The second tab lists the properties.
    await tester.tap(find.byIcon(Icons.map_outlined).last);
    await settle();
    await shot(tester, 'flow_0_maps');
    await tester.tap(find.textContaining('Your spot').first);
    await settle();
    await shot(tester, 'flow_1_property');

    await tester.tap(find.text('Start tracking').first);
    await settle();
    await shot(tester, 'flow_2_setup');
    await tester.tap(find.widgetWithText(FilledButton, 'Start tracking').last);
    // The job screen reads its offline draft from disk before it opens.
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 300)));
      await settle(3);
    }
    expect(find.byType(CircularProgressIndicator), findsNothing,
        reason: 'the live map should have opened');
    // Let the simulated walk cover some of the yard.
    await settle(60);
    await shot(tester, 'flow_3_tracking');

    restore();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 5));
  });
}
