class AppConstants {
  /// The live CoverTrack web app. Email links (password reset, sign-up
  /// confirm) sent from the phone app open here.
  static const String webAppUrl = String.fromEnvironment(
    'WEB_APP_URL',
    defaultValue: 'https://proximateprime.github.io/probable-succotash/',
  );

  // CoverTrack's backend lives in the shared jarvis-apps Supabase project.
  // Override either value at build time with
  // --dart-define=SUPABASE_URL=... --dart-define=SUPABASE_ANON_KEY=...
  static const String supabaseUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://grfzonxwnqzzjshmsinc.supabase.co',
  );
  // Publishable (client) key: safe to ship in the app, access is limited by RLS.
  static const String supabaseAnonKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: 'sb_publishable_RpMuu4BOUBZ-YJWNhsboBA_aDVmahNe',
  );
  // Stripe publishable key — get from stripe.com/dashboard > Developers > API keys
  // Use pk_test_... for testing, pk_live_... for production
  static const String stripePublishableKey = 'pk_test_REPLACE_WITH_YOUR_KEY';

  // Dev/beta flag: when true, plan activation bypasses payment and updates tier directly.
  // Set to true during beta (no charges). Flip to false when Stripe keys + price IDs are live.
  static const bool enableFreeBetaPlanActivation = true;

  static const int gpsUpdateIntervalSeconds = 3;
  static const int hobbyistMaxActiveMaps = 1;
  static const int individualMaxActiveMaps = 3;

  static const double defaultMapZoom = 16.0;
  static const double minMapZoom = 10.0;
  static const double maxMapZoom = 22.0;
}
