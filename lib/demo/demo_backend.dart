import 'package:latlong2/latlong.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../models/property_model.dart';
import '../models/session_model.dart';
import '../models/user_model.dart';
import '../services/supabase_service.dart';
import 'demo_fields.dart';

/// Stand-in for [SupabaseService] in the public web demo.
///
/// Keeps a signed-in demo account, its properties and its jobs in memory,
/// so the real screens run with no sign-in and nothing is ever sent to a
/// database. Everything resets when the page reloads.
class DemoSupabaseService extends SupabaseService {
  DemoSupabaseService({required DemoField yourSpot, this.onJobStarted})
      : super.forSubclass() {
    _seed(yourSpot);
  }

  /// Told which field a new job is on, so the simulated walk covers it.
  final void Function(DemoField? field)? onJobStarted;

  static const String demoUserId = '00000000-0000-4000-8000-00000000d3e0';
  static const String demoEmail = 'demo@covertrack.app';

  final _uuid = const Uuid();
  late Map<String, dynamic> _profile;
  final Map<String, Map<String, dynamic>> _properties = {};
  final Map<String, Map<String, dynamic>> _sessions = {};

  final User _user = User(
    id: demoUserId,
    appMetadata: const {},
    userMetadata: const {'full_name': 'Demo user'},
    aud: 'authenticated',
    email: demoEmail,
    createdAt: DateTime.now().toIso8601String(),
  );

  // ---------------------------------------------------------------------
  // Seed data: all made up.
  // ---------------------------------------------------------------------

  void _seed(DemoField yourSpot) {
    final now = DateTime.now();
    _profile = {
      'id': demoUserId,
      'email': demoEmail,
      'role': 'solo_professional',
      'tier': 'solo_professional',
      'active_maps_count': 2,
      'overlap_threshold': 25,
      'first_login': false,
      // true makes the dashboard open the quick tour once.
      'has_seen_onboarding': true,
      'created_at': now.subtract(const Duration(days: 40)).toIso8601String(),
    };

    final yardId = _addProperty(
      field: yourSpot,
      notes: 'A sample yard placed where you are. Start a job and walk it, '
          'or let the demo walk it for you.',
      treatment: 'Fertilizer',
      created: now.subtract(const Duration(days: 2)),
    );

    final park = DemoField.sample;
    final parkId = _addProperty(
      field: park,
      address: 'Sample public park lawn',
      notes: 'Sample job: the six ball-field infields are no-spray zones.',
      treatment: 'Weed control',
      created: now.subtract(const Duration(days: 30)),
    );

    // One finished job on the park lawn, so history and reports have data.
    final plan = SprayJobPlan.build(park, swathFeet: 20);
    final start = now.subtract(const Duration(days: 6, hours: 3));
    final paths = <Map<String, dynamic>>[];
    for (var i = 0; i < plan.points.length; i += 3) {
      final p = plan.points[i];
      paths.add({
        'latitude': p.position.latitude,
        'longitude': p.position.longitude,
        'accuracy': 2.5,
        'timestamp': start
            .add(Duration(milliseconds: (p.timeSeconds * 1000).round()))
            .toIso8601String(),
      });
    }
    final id = _uuid.v4();
    _sessions[id] = {
      'id': id,
      'property_id': parkId,
      'user_id': demoUserId,
      'start_time': start.toIso8601String(),
      'end_time': start
          .add(Duration(seconds: plan.durationSeconds.round()))
          .toIso8601String(),
      'is_completed': true,
      'paths': paths,
      'coverage_percent': 96.4,
      'total_distance_miles': plan.lengthMeters / 1609.34,
      'duration_seconds': plan.durationSeconds.round(),
      'swath_width_feet': 20,
      'tank_capacity_gallons': 50,
      'application_rate_per_acre': 1.5,
      'application_rate_unit': 'gal',
      'chemical_cost_per_unit': 12,
      'overlap_percent': 6.8,
      'overlap_savings_estimate': 14.2,
      'overlap_threshold': 25,
      'created_at': start.toIso8601String(),
    };
    _properties[parkId]!['last_application'] =
        start.toIso8601String().substring(0, 10);

    // Keep the yard first in lists.
    _properties[yardId]!['created_at'] = now.toIso8601String();
  }

  String _addProperty({
    required DemoField field,
    String? address,
    String? notes,
    String? treatment,
    required DateTime created,
  }) {
    final id = _uuid.v4();
    List<List<double>> ring(List<LatLng> pts) => [
          ...pts.map((p) => [p.longitude, p.latitude]),
          [pts.first.longitude, pts.first.latitude],
        ];
    final center = field.center;
    _properties[id] = {
      'id': id,
      'owner_id': demoUserId,
      'name': field.name,
      'address': address,
      'notes': notes,
      'latitude': center.latitude,
      'longitude': center.longitude,
      'assigned_to': <String>[],
      'map_geojson': {
        'type': 'Polygon',
        'coordinates': [ring(field.boundary)],
      },
      'outer_boundary': {
        'type': 'Polygon',
        'coordinates': [ring(field.boundary)],
      },
      'boundary_mode': 'walk',
      'exclusion_zones': [
        for (final z in field.exclusions)
          {
            'polygon': {
              'type': 'Polygon',
              'coordinates': [ring(z)],
            },
            'zone_type': 'exclusion_zone',
            'notes': 'No spray',
          },
      ],
      'special_zones': <Map<String, dynamic>>[],
      'treatment_type': treatment,
      'frequency_days': 30,
      'application_rate_per_acre': 1.5,
      'application_rate_unit': 'gal',
      'chemical_cost_per_unit': 12,
      'default_tank_capacity_gallons': 50,
      'created_at': created.toIso8601String(),
    };
    return id;
  }

  // ---------------------------------------------------------------------
  // Auth: always the demo account.
  // ---------------------------------------------------------------------

  @override
  SupabaseClient get client => Supabase.instance.client;

  @override
  User? get currentUser => _user;

  @override
  String? get currentUserId => demoUserId;

  @override
  bool get isAuthenticated => true;

  @override
  Future<AuthResponse> signUp({
    required String email,
    required String password,
  }) async =>
      AuthResponse(user: _user);

  @override
  Future<AuthResponse> signIn({
    required String email,
    required String password,
  }) async =>
      AuthResponse(user: _user);

  @override
  Future<void> resetPassword({required String email}) async {}

  @override
  Future<void> resendSignupConfirmation({required String email}) async {}

  @override
  Future<void> signOut() async {}

  // ---------------------------------------------------------------------
  // Profile
  // ---------------------------------------------------------------------

  @override
  Future<UserProfile?> fetchUserProfile(String userId) async =>
      userId == demoUserId ? UserProfile.fromJson(_profile) : null;

  @override
  Future<UserProfile?> fetchCurrentUserProfile() async =>
      UserProfile.fromJson(_profile);

  @override
  Future<void> createUserProfile({
    required String userId,
    required String email,
  }) async {}

  @override
  Future<UserProfile?> ensureCurrentUserProfile() async =>
      UserProfile.fromJson(_profile);

  @override
  Future<List<UserProfile>> fetchAssignableWorkers() async => const [];

  @override
  Future<UserProfile?> findWorkerByEmail(String email) async => null;

  @override
  Future<void> setBetaPlan(String tier) async {
    final normalized = UserProfile.normalizeTierValue(tier);
    _profile['tier'] = normalized;
    if (normalized == 'corporate') _profile['role'] = 'corporate_admin';
  }

  @override
  Future<String> createCrewInvite() async =>
      throw Exception('Crew invites need a real account. Sign up to try them.');

  @override
  Future<String> joinCrew(String code) async =>
      throw Exception('Joining a crew needs a real account. Sign up to try it.');

  @override
  Future<void> updatePassword(String newPassword) async {}

  @override
  Future<void> updateCurrentUserOverlapThreshold(double threshold) async {
    _profile['overlap_threshold'] = threshold;
  }

  @override
  Future<void> markFirstLoginComplete() async {
    _profile['first_login'] = false;
  }

  @override
  Future<void> updateHasSeenOnboarding(bool shouldShow) async {
    _profile['has_seen_onboarding'] = shouldShow;
  }

  // ---------------------------------------------------------------------
  // Properties
  // ---------------------------------------------------------------------

  List<Map<String, dynamic>> get _sortedProperties {
    final list = _properties.values.toList()
      ..sort((a, b) =>
          (b['created_at'] as String).compareTo(a['created_at'] as String));
    return list;
  }

  @override
  Future<List<Property>> fetchUserProperties(String userId,
          {required String userRole}) async =>
      _sortedProperties.map(Property.fromJson).toList();

  @override
  Future<int> syncCurrentUserActiveMapsCount() async {
    _profile['active_maps_count'] = _properties.length;
    return _properties.length;
  }

  MapLimitCheckResult get _unlimited => MapLimitCheckResult(
        allowed: true,
        activeCount: _properties.length,
        maxMaps: -1,
        tier: _profile['tier'] as String,
        message: 'Unlimited maps allowed.',
      );

  @override
  Future<MapLimitCheckResult> checkUserCanAddMap({
    String? userId,
    bool refreshCount = false,
  }) async =>
      _unlimited;

  @override
  Future<MapLimitCheckResult> checkCurrentUserMapLimit() async => _unlimited;

  @override
  Future<Property?> fetchProperty(String propertyId) async {
    final p = _properties[propertyId];
    return p == null ? null : Property.fromJson(p);
  }

  @override
  Future<String> createProperty({
    required String name,
    String? address,
    required String ownerId,
    String? notes,
    Map<String, dynamic>? mapGeojson,
  }) async {
    final id = _uuid.v4();
    _properties[id] = {
      'id': id,
      'owner_id': demoUserId,
      'name': name,
      'address': address,
      'notes': notes,
      'assigned_to': <String>[],
      'map_geojson': mapGeojson,
      'exclusion_zones': <Map<String, dynamic>>[],
      'special_zones': <Map<String, dynamic>>[],
      'created_at': DateTime.now().toIso8601String(),
    };
    await syncCurrentUserActiveMapsCount();
    return id;
  }

  void _patchProperty(String id, Map<String, dynamic> data) {
    final p = _properties[id];
    if (p == null) throw Exception('Property not found');
    p.addAll(data);
  }

  @override
  Future<void> updateProperty(
          String propertyId, Map<String, dynamic> data) async =>
      _patchProperty(propertyId, data);

  @override
  Future<void> deleteProperty(String propertyId) async {
    _properties.remove(propertyId);
    _sessions.removeWhere((_, s) => s['property_id'] == propertyId);
    await syncCurrentUserActiveMapsCount();
  }

  @override
  Future<void> updatePropertyAssignments({
    required String propertyId,
    required List<String> assignedTo,
  }) async =>
      _patchProperty(propertyId, {'assigned_to': assignedTo});

  @override
  Future<void> updateExclusionZones({
    required String propertyId,
    required List<Map<String, dynamic>> zones,
  }) async =>
      _patchProperty(propertyId, {'exclusion_zones': zones});

  @override
  Future<void> updateOuterBoundary({
    required String propertyId,
    required Map<String, dynamic>? outerBoundary,
  }) async =>
      _patchProperty(propertyId, {'outer_boundary': outerBoundary});

  @override
  Future<void> updateRecommendedPath({
    required String propertyId,
    required Map<String, dynamic>? recommendedPath,
  }) async =>
      _patchProperty(propertyId, {'recommended_path': recommendedPath});

  // ---------------------------------------------------------------------
  // Jobs (tracking sessions)
  // ---------------------------------------------------------------------

  @override
  Future<String> createTrackingSession({
    required String propertyId,
    required String userId,
    double? tankCapacityGallons,
    double? applicationRatePerAcre,
    String? applicationRateUnit,
    double? chemicalCostPerUnit,
    double? overlapThreshold,
  }) async {
    final id = _uuid.v4();
    final now = DateTime.now().toIso8601String();
    _sessions[id] = {
      'id': id,
      'property_id': propertyId,
      'user_id': demoUserId,
      'start_time': now,
      'is_completed': false,
      'paths': <Map<String, dynamic>>[],
      'tank_capacity_gallons': tankCapacityGallons,
      'application_rate_per_acre': applicationRatePerAcre,
      'application_rate_unit': applicationRateUnit,
      'chemical_cost_per_unit': chemicalCostPerUnit,
      'overlap_threshold': overlapThreshold,
      'created_at': now,
    };
    onJobStarted?.call(fieldOf(_properties[propertyId]));
    return id;
  }

  /// The property's drawn boundary and no-spray zones as a [DemoField], or
  /// null when it has no boundary yet.
  static DemoField? fieldOf(Map<String, dynamic>? property) {
    if (property == null) return null;
    List<LatLng>? ringOf(dynamic geo) {
      if (geo is! Map || geo['type'] != 'Polygon') return null;
      final coords = geo['coordinates'];
      if (coords is! List || coords.isEmpty || coords.first is! List) {
        return null;
      }
      final ring = <LatLng>[];
      for (final c in coords.first as List) {
        if (c is List && c.length >= 2) {
          ring.add(LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()));
        }
      }
      if (ring.length > 3 &&
          ring.first.latitude == ring.last.latitude &&
          ring.first.longitude == ring.last.longitude) {
        ring.removeLast();
      }
      return ring.length >= 3 ? ring : null;
    }

    final boundary =
        ringOf(property['outer_boundary']) ?? ringOf(property['map_geojson']);
    if (boundary == null) return null;
    final exclusions = <List<LatLng>>[];
    final zones = property['exclusion_zones'];
    if (zones is List) {
      for (final z in zones) {
        final ring = z is Map ? ringOf(z['polygon'] ?? z) : null;
        if (ring != null) exclusions.add(ring);
      }
    }
    return DemoField(
      name: property['name'] as String? ?? 'Field',
      boundary: boundary,
      exclusions: exclusions,
    );
  }

  TrackingSession? _session(String id) {
    final s = _sessions[id];
    return s == null ? null : TrackingSession.fromJson(s);
  }

  @override
  Future<TrackingSession?> fetchTrackingSession(String sessionId) async =>
      _session(sessionId);

  List<TrackingSession> _sessionsWhere(
      bool Function(Map<String, dynamic>) test) {
    final list = _sessions.values.where(test).toList()
      ..sort((a, b) =>
          (b['start_time'] as String).compareTo(a['start_time'] as String));
    return list.map(TrackingSession.fromJson).toList();
  }

  @override
  Future<List<TrackingSession>> fetchPropertySessions(
          String propertyId) async =>
      _sessionsWhere((s) => s['property_id'] == propertyId);

  @override
  Future<double?> fetchLatestPropertySwathWidthFeet(String propertyId) async {
    for (final s in await fetchPropertySessions(propertyId)) {
      if (s.swathWidthFeet != null) return s.swathWidthFeet;
    }
    return null;
  }

  void _patchSession(String id, Map<String, dynamic> data) {
    final s = _sessions[id];
    if (s == null) throw Exception('Session not found');
    s.addAll(data);
  }

  @override
  Future<void> completeTrackingSession({
    required String sessionId,
    required double coveragePercent,
    String? proofPdfUrl,
    String? rawGnssData,
    Map<String, dynamic>? extraData,
  }) async {
    _patchSession(sessionId, {
      'end_time': DateTime.now().toIso8601String(),
      'coverage_percent': coveragePercent,
      'proof_pdf_url': proofPdfUrl,
      'is_completed': true,
      if (rawGnssData != null && rawGnssData.isNotEmpty)
        'raw_gnss_data': rawGnssData,
      ...?extraData,
    });
  }

  @override
  Future<void> updateSessionRawGnssData({
    required String sessionId,
    required String rawGnssData,
  }) async =>
      _patchSession(sessionId, {'raw_gnss_data': rawGnssData});

  @override
  Future<void> updateSessionProofPdfUrl({
    required String sessionId,
    required String proofPdfUrl,
  }) async =>
      _patchSession(sessionId, {'proof_pdf_url': proofPdfUrl});

  @override
  Future<void> updateSessionPaths(
          String sessionId, List<TrackingPath> paths) async =>
      _patchSession(
          sessionId, {'paths': paths.map((p) => p.toJson()).toList()});

  @override
  Future<void> updateSessionChecklistData({
    required String sessionId,
    required Map<String, dynamic> checklistData,
  }) async =>
      _patchSession(sessionId, {'checklist_data': checklistData});

  @override
  Future<List<TrackingSession>> fetchUserSessions(
    String userId, {
    required DateTime dateFrom,
    required DateTime dateTo,
  }) async =>
      _sessionsWhere((s) {
        final t = DateTime.parse(s['start_time'] as String);
        return !t.isBefore(dateFrom) && !t.isAfter(dateTo);
      });

  @override
  Future<Map<String, List<TrackingSession>>> fetchTeamSessions(
    String adminId, {
    required DateTime dateFrom,
    required DateTime dateTo,
  }) async =>
      const {};

  @override
  Future<List<UserProfile>> fetchTeamWorkers(String adminId) async => const [];

  @override
  Future<int> fetchMapsCount(String adminId) async => _properties.length;
}
