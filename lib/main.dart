import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:provider/provider.dart';
import 'constants/app_constants.dart';
import 'utils/app_theme.dart';
import 'utils/local_storage_service.dart';
import 'utils/theme_controller.dart';
import 'services/supabase_service.dart';
import 'services/map_service.dart';
import 'services/payment_service.dart';
import 'services/offline_session_service.dart';
import 'screens/about_page.dart';
import 'screens/analytics_screen.dart';
import 'screens/landing_page.dart';
import 'screens/login_screen.dart';
import 'screens/home_dashboard.dart';
import 'screens/set_new_password_screen.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // A reset link opens the web app with the recovery token in the address.
  final openedFromResetLink = isPasswordRecoveryLink(Uri.base);

  await Supabase.initialize(
    url: AppConstants.supabaseUrl,
    anonKey: AppConstants.supabaseAnonKey,
    // Implicit links carry the sign-in in the link itself, so a reset asked
    // for in the phone app still works when the email opens in a browser.
    authOptions: const FlutterAuthClientOptions(
      authFlowType: AuthFlowType.implicit,
    ),
  );

  final supabaseService = SupabaseService();
  await supabaseService.initialize(
    url: AppConstants.supabaseUrl,
    anonKey: AppConstants.supabaseAnonKey,
  );

  MapService();
  PaymentService().initialize(AppConstants.stripePublishableKey);

  await LocalStorageService().initialize();
  await OfflineSessionService().initialize();
  final themeController = ThemeController(LocalStorageService());
  await themeController.initialize();

  // A saved sign-in skips the landing page and opens the dashboard.
  final hasSession = Supabase.instance.client.auth.currentSession != null;

  runApp(CoverTrackApp(
    themeController: themeController,
    startSignedIn: hasSession,
    startInPasswordReset: openedFromResetLink,
  ));
}

/// True when [uri] is a Supabase password-reset link coming back to the app.
bool isPasswordRecoveryLink(Uri uri) {
  bool hasRecovery(String part) {
    if (part.isEmpty) return false;
    try {
      return Uri.splitQueryString(part)['type'] == 'recovery';
    } catch (_) {
      return false;
    }
  }

  return hasRecovery(uri.fragment) || uri.queryParameters['type'] == 'recovery';
}

class CoverTrackApp extends StatefulWidget {
  const CoverTrackApp({
    Key? key,
    required this.themeController,
    this.startSignedIn = false,
    this.startInPasswordReset = false,
    this.initialRoute,
  }) : super(key: key);

  final ThemeController themeController;
  final bool startSignedIn;
  final bool startInPasswordReset;

  /// Overrides the first screen. The web demo opens straight on '/home'.
  final String? initialRoute;

  @override
  State<CoverTrackApp> createState() => _CoverTrackAppState();
}

class _CoverTrackAppState extends State<CoverTrackApp> {
  final _navigatorKey = GlobalKey<NavigatorState>();
  StreamSubscription<AuthState>? _authSub;
  bool _showingReset = false;

  @override
  void initState() {
    super.initState();
    _showingReset = widget.startInPasswordReset;
    _authSub = Supabase.instance.client.auth.onAuthStateChange.listen((data) {
      if (data.event != AuthChangeEvent.passwordRecovery || _showingReset) {
        return;
      }
      _showingReset = true;
      _navigatorKey.currentState
          ?.pushNamedAndRemoveUntil('/reset-password', (_) => false);
    });
  }

  @override
  void dispose() {
    _authSub?.cancel();
    super.dispose();
  }

  ThemeController get themeController => widget.themeController;

  String get _startRoute =>
      widget.initialRoute ??
      (widget.startInPasswordReset
          ? '/reset-password'
          : (widget.startSignedIn ? '/home' : '/'));

  static final Map<String, WidgetBuilder> _routes = {
    '/': (context) => const LandingPage(),
    '/about': (context) => const AboutPage(),
    '/analytics': (context) => const AnalyticsScreen(),
    '/login': (context) => const LoginScreen(),
    '/signup': (context) => const LoginScreen(startInSignUpMode: true),
    '/home': (context) => const HomeDashboard(),
    '/home_dashboard': (context) => const HomeDashboard(),
    '/reset-password': (context) => const SetNewPasswordScreen(),
  };

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<SupabaseService>(create: (_) => SupabaseService()),
        Provider<MapService>(create: (_) => MapService()),
        Provider<PaymentService>(create: (_) => PaymentService()),
        Provider<LocalStorageService>(create: (_) => LocalStorageService()),
        ChangeNotifierProvider<ThemeController>.value(value: themeController),
      ],
      child: Consumer<ThemeController>(
        builder: (context, controller, child) => MaterialApp(
          title: 'CoverTrack',
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme(),
          darkTheme: AppTheme.darkTheme(),
          themeMode: controller.themeMode,
          navigatorKey: _navigatorKey,
          initialRoute: _startRoute,
          routes: _routes,
          // Open only the start screen. The default would also push '/'
          // under '/home', so Back on the dashboard would show the landing page.
          onGenerateInitialRoutes: (requestedRoute) {
            // On the web an email link's address (for example
            // #access_token=...) arrives here as the route name, so fall
            // back to the start screen we worked out ourselves.
            final initialRoute = widget.initialRoute ??
                (widget.startInPasswordReset
                    ? '/reset-password'
                    : (_routes.containsKey(requestedRoute)
                        ? requestedRoute
                        : (widget.startSignedIn ? '/home' : '/')));
            final builder = _routes[initialRoute]!;
            return [
              MaterialPageRoute<void>(
                settings: RouteSettings(name: initialRoute),
                builder: builder,
              ),
            ];
          },
        ),
      ),
    );
  }
}

