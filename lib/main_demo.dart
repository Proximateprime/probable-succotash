import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'constants/app_constants.dart';
import 'demo/demo_backend.dart';
import 'demo/demo_fields.dart';
import 'demo/demo_location.dart';
import 'demo/demo_shell.dart';
import 'demo/start_signal.dart';
import 'main.dart';
import 'services/map_service.dart';
import 'services/network_status_service.dart';
import 'services/offline_session_service.dart';
import 'services/payment_service.dart';
import 'services/storage_service.dart';
import 'services/supabase_service.dart';
import 'utils/local_storage_service.dart';
import 'utils/map_tile_defaults.dart';
import 'utils/theme_controller.dart';

/// Public web demo of CoverTrack.
///
/// Runs the real app with no sign-in. A stand-in backend keeps a sample
/// account and sample jobs in memory, and the demo yard is drawn at the
/// visitor's own location when the browser shares it.
///
/// Build: flutter build web --release -t lib/main_demo.dart
void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // A few screens reach the Supabase client directly. Starting it keeps
  // them from crashing; the demo backend never writes anything through it.
  await Supabase.initialize(
    url: AppConstants.supabaseUrl,
    anonKey: AppConstants.supabaseAnonKey,
  );

  // Nothing to reach: the demo's data lives in the page.
  NetworkStatusService.probeOverride = () async => true;
  StorageService.uploadsDisabled = true;

  // Imagery that covers the whole world, since visitors can be anywhere.
  MapTileDefaults.satelliteOverride =
      'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}';

  final realLocation = GeolocatorPlatform.instance;
  // The intro page asks for the location when the visitor presses Start,
  // so the browser's prompt follows their click and an explanation.
  final start = await waitForStart();
  final visitor =
      start.fromIntro ? start.position : await locateVisitor(realLocation);
  final yard = DemoField.around(visitor ?? _sampleSpot);

  final location = DemoLocationPlatform(
    real: realLocation,
    homeField: yard,
    realLocationAllowed: visitor != null,
    userId: DemoSupabaseService.demoUserId,
  );
  GeolocatorPlatform.instance = location;

  SupabaseService.overrideInstance(
    DemoSupabaseService(yourSpot: yard, onJobStarted: location.startJobOn),
  );

  MapService();
  PaymentService().initialize(AppConstants.stripePublishableKey);
  await LocalStorageService().initialize();
  await OfflineSessionService().initialize();
  final themeController = ThemeController(LocalStorageService());
  await themeController.initialize();

  runApp(
    DemoShell(
      location: location,
      placedAtVisitor: visitor != null,
      app: CoverTrackApp(
        themeController: themeController,
        initialRoute: '/home',
      ),
    ),
  );
}

/// Where the demo yard goes when the browser doesn't share a location:
/// a public lawn (Sheep Meadow, Central Park).
const LatLng _sampleSpot = LatLng(40.77175, -73.97475);
