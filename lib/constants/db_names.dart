/// Names of CoverTrack's tables, functions and storage buckets.
///
/// CoverTrack shares a Supabase project with other apps, so everything it
/// owns there carries a `ct_` (tables, functions) or `ct-` (buckets) prefix.
/// The matching schema is in migrations/020_covertrack_shared_project.sql
/// and migrations/021_covertrack_rls_and_map_limits.sql (crew invites and
/// the beta plan picker: migrations/025_covertrack_crew_invites.sql).
class DbNames {
  DbNames._();

  static const String profiles = 'ct_profiles';
  static const String properties = 'ct_properties';
  static const String trackingSessions = 'ct_tracking_sessions';
  static const String bugReports = 'ct_bug_reports';

  static const String incrementActiveMaps = 'ct_increment_active_maps';
  static const String checkMapLimit = 'ct_check_map_limit';
  static const String checkUserCanAddMap = 'ct_check_user_can_add_map';
  static const String findWorkerByEmail = 'ct_find_worker_by_email';
  static const String createCrewInvite = 'ct_create_crew_invite';
  static const String joinCrew = 'ct_join_crew';
  static const String setBetaPlan = 'ct_set_beta_plan';

  static const String proofPdfsBucket = 'ct-proof-pdfs';
  static const String orthomosaicsBucket = 'ct-orthomosaics';
}
