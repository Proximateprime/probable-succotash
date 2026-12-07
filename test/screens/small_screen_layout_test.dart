// Pumps CoverTrack's screens at small phone sizes, in light and dark mode
// and with larger text (up to Android's largest, 2x), and fails on any
// layout overflow or build error.
//
// Uses a placeholder Supabase address and no signed-in user, so screens that
// load data show their empty or signed-out state. The property is a made-up
// sample, not a real customer's.
import 'package:covertrack/models/property_model.dart';
import 'package:covertrack/screens/about_page.dart';
import 'package:covertrack/screens/analytics_screen.dart';
import 'package:covertrack/screens/bug_report_screen.dart';
import 'package:covertrack/screens/home_dashboard.dart';
import 'package:covertrack/screens/job_summary_screen.dart';
import 'package:covertrack/screens/landing_page.dart';
import 'package:covertrack/screens/login_screen.dart';
import 'package:covertrack/screens/onboarding_screen.dart';
import 'package:covertrack/screens/plan_selection_screen.dart';
import 'package:covertrack/screens/property_detail_screen.dart';
import 'package:covertrack/screens/team_overview_screen.dart';
import 'package:covertrack/screens/walk_boundary_setup.dart';
import 'package:covertrack/services/map_service.dart';
import 'package:covertrack/services/payment_service.dart';
import 'package:covertrack/services/supabase_service.dart';
import 'package:covertrack/utils/app_theme.dart';
import 'package:covertrack/utils/local_storage_service.dart';
import 'package:covertrack/widgets/crew_invite_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/real_fonts.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await loadRealFonts();
    await SupabaseService().initialize(
      url: 'https://example.supabase.co',
      anonKey: 'test-anon-key',
    );
  });

  final sampleProperty = Property(
    id: 'sample-1',
    name: 'Sample Park North Field With A Long Name',
    address: '1 Sample Road',
    treatmentType: 'Pre-emergent herbicide',
    frequencyDays: 60,
    createdAt: DateTime(2026, 1, 1),
  );

  final screens = <String, Widget Function()>{
    'landing': () => const LandingPage(),
    'login': () => const LoginScreen(),
    'sign up': () => const LoginScreen(startInSignUpMode: true),
    'about': () => const AboutPage(),
    'bug report': () => const BugReportScreen(),
    'onboarding': () => const OnboardingScreen(),
    'plan selection': () => PlanSelectionScreen(onPlanSelected: () {}),
    'home': () => const HomeDashboard(),
    'analytics': () => const AnalyticsScreen(),
    'team overview': () => const TeamOverviewScreen(),
    'property detail': () => PropertyDetailScreen(property: sampleProperty),
    'boundary chooser': () => WalkBoundarySetupScreen(
          property: sampleProperty,
          onSaved: () async {},
        ),
    'join a crew': () => const _OpenOnStart(open: showJoinCrewDialog),
    'invite a crew member': () =>
        const _OpenOnStart(open: showCrewInviteSheet),
    'job summary': () => const JobSummaryScreen(
          propertyName: 'Sample Park North Field With A Long Name',
          propertyId: 'sample-1',
          sessionId: 'sample-session',
          acresCovered: 12.345,
          coveragePercent: 97.4,
          timeTakenSeconds: 5432,
          overlapPercent: 8.2,
          estimatedChemicalUsed: 24.7,
          potentialSavings: 31.5,
          applicationRateUnit: 'gal',
        ),
  };

  // 360x740 is a common Android size; 320x640 is the smallest phone still
  // in use (older iPhone SE and budget Androids).
  const sizes = [Size(360, 740), Size(320, 640)];

  for (final size in sizes) {
    for (final dark in [false, true]) {
      for (final textScale in [1.0, 1.3, 2.0]) {
        for (final entry in screens.entries) {
          final label = '${entry.key} fits '
              '${size.width.toInt()}x${size.height.toInt()} '
              '(${dark ? 'dark' : 'light'}, text x$textScale)';
          testWidgets(label, (tester) async {
            tester.view.physicalSize = size * 3.0;
            tester.view.devicePixelRatio = 3.0;
            addTearDown(tester.view.reset);

            await tester.pumpWidget(
              MultiProvider(
                providers: [
                  Provider<SupabaseService>(create: (_) => SupabaseService()),
                  Provider<MapService>(create: (_) => MapService()),
                  Provider<PaymentService>(create: (_) => PaymentService()),
                  Provider<LocalStorageService>(
                    create: (_) => LocalStorageService(),
                  ),
                ],
                child: MaterialApp(
                  theme: AppTheme.lightTheme(),
                  darkTheme: AppTheme.darkTheme(),
                  themeMode: dark ? ThemeMode.dark : ThemeMode.light,
                  builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(context)
                        .copyWith(textScaler: TextScaler.linear(textScale)),
                    child: child!,
                  ),
                  onGenerateRoute: (settings) => MaterialPageRoute(
                    builder: (_) => const LoginScreen(),
                    settings: settings,
                  ),
                  home: entry.value(),
                ),
              ),
            );
            // A few frames so loads finish and any redirect settles.
            for (var i = 0; i < 6; i++) {
              await tester.pump(const Duration(milliseconds: 300));
            }

            final exception = tester.takeException();
            expect(exception, isNull, reason: '$label threw $exception');
          });
        }
      }
    }
  }
}

/// Opens a dialog or sheet right after the first frame, so its layout is
/// checked like a screen.
class _OpenOnStart extends StatefulWidget {
  const _OpenOnStart({required this.open});

  final Future<Object?> Function(BuildContext context) open;

  @override
  State<_OpenOnStart> createState() => _OpenOnStartState();
}

class _OpenOnStartState extends State<_OpenOnStart> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.open(context);
    });
  }

  @override
  Widget build(BuildContext context) => const Scaffold();
}
