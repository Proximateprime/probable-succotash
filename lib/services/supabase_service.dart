import 'package:flutter/foundation.dart' show kIsWeb, protected;
import 'package:supabase_flutter/supabase_flutter.dart';
import '../constants/app_constants.dart';
import 'package:logger/logger.dart';
import '../models/user_model.dart';
import '../models/property_model.dart';
import '../models/session_model.dart';
import '../constants/db_names.dart';
import '../utils/crew_code.dart';
import '../utils/paged_fetch.dart';
import 'storage_service.dart';

class MapLimitCheckResult {
  const MapLimitCheckResult({
    required this.allowed,
    required this.activeCount,
    required this.maxMaps,
    required this.tier,
    required this.message,
  });

  final bool allowed;
  final int activeCount;
  final int maxMaps;
  final String tier;
  final String message;
}

/// What to tell someone whose plan has no maps left.
String mapLimitReachedMessage(int activeCount, int maxMaps) {
  final used = maxMaps < 0 ? '$activeCount' : '$activeCount of $maxMaps';
  return "You're using $used maps on your plan. "
      'Upgrade to add more properties.';
}

class SupabaseService {
  static SupabaseService _instance = SupabaseService._internal();

  factory SupabaseService() {
    return _instance;
  }

  SupabaseService._internal();

  /// For a stand-in backend (the web demo) that extends this class.
  @protected
  SupabaseService.forSubclass();

  /// Swaps the app-wide instance. Call before any screen is built.
  static void overrideInstance(SupabaseService service) {
    _instance = service;
  }

  late SupabaseClient _client;

  static const String _signedOutMessage =
      'You are signed out. Please sign in again.';
  final Logger _logger = Logger();

  Future<void> initialize({
    required String url,
    required String anonKey,
  }) async {
    await Supabase.initialize(url: url, anonKey: anonKey);
    _client = Supabase.instance.client;
    _logger.i('Supabase initialized');
  }

  SupabaseClient get client => _client;
  User? get currentUser => _client.auth.currentUser;
  String? get currentUserId => currentUser?.id;
  bool get isAuthenticated => currentUser != null;

  // AUTH
  /// Where email links (confirm, reset) should send the user back to.
  ///
  /// On the web this is the page the app is served from, so links come back
  /// to CoverTrack and not to the shared project's default site. In the
  /// phone app it is the live CoverTrack web app, because the shared
  /// project's default site is not CoverTrack.
  static String? authRedirectUrl([Uri? base]) {
    if (base == null && !kIsWeb) return AppConstants.webAppUrl;
    final uri = base ?? Uri.base;
    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: uri.path,
    ).toString();
  }

  Future<AuthResponse> signUp({
    required String email,
    required String password,
  }) async {
    try {
      return await _client.auth.signUp(
        email: email,
        password: password,
        emailRedirectTo: authRedirectUrl(),
      );
    } catch (e) {
      _logger.e('Sign up error: $e');
      rethrow;
    }
  }

  Future<AuthResponse> signIn({
    required String email,
    required String password,
  }) async {
    try {
      return await _client.auth.signInWithPassword(
        email: email,
        password: password,
      );
    } catch (e) {
      _logger.e('Sign in error: $e');
      rethrow;
    }
  }

  Future<void> resetPassword({
    required String email,
  }) async {
    try {
      await _client.auth.resetPasswordForEmail(
        email,
        redirectTo: authRedirectUrl(),
      );
      _logger.i('Password reset email sent to: $email');
    } catch (e) {
      _logger.e('Reset password error: $e');
      rethrow;
    }
  }

  /// Sets a new password for the user signed in by a reset link.
  Future<void> updatePassword(String newPassword) async {
    await _client.auth.updateUser(UserAttributes(password: newPassword));
  }

  Future<void> resendSignupConfirmation({
    required String email,
  }) async {
    try {
      await _client.auth.resend(
        type: OtpType.signup,
        email: email,
        emailRedirectTo: authRedirectUrl(),
      );
      _logger.i('Signup confirmation resent to: $email');
    } catch (e) {
      _logger.e('Resend signup confirmation error: $e');
      rethrow;
    }
  }

  Future<void> signOut() async {
    try {
      StorageService.clearOrthomosaicUrlCache();
      await _client.auth.signOut();
      _logger.i('User signed out');
    } catch (e) {
      _logger.e('Sign out error: $e');
      rethrow;
    }
  }

  // USER PROFILE (profiles table, RLS: auth.uid() = id)
  Future<UserProfile?> fetchUserProfile(String userId) async {
    try {
      final response =
          await _client.from(DbNames.profiles).select().eq('id', userId).single();
      return UserProfile.fromJson(response);
    } catch (e) {
      _logger.e('Fetch user profile error: $e');
      return null;
    }
  }

  Future<UserProfile?> fetchCurrentUserProfile() async {
    if (currentUserId == null) return null;
    return fetchUserProfile(currentUserId!);
  }

  Future<void> createUserProfile({
    required String userId,
    required String email,
  }) async {
    try {
      await _client.from(DbNames.profiles).insert({
        'id': userId,
        'email': email,
        'role': 'hobbyist',
        'tier': 'hobbyist',
        'active_maps_count': 0,
        'overlap_threshold': 25,
        'first_login': true,
        'has_seen_onboarding': true,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });
      _logger.i('User profile created: $userId');
    } catch (e) {
      _logger.e('Create user profile error: $e');
      rethrow;
    }
  }

  /// Ensures current user has a profile. Creates one if missing.
  /// Called on app init as safety check for existing auth users.
  Future<UserProfile?> ensureCurrentUserProfile() async {
    if (currentUserId == null) return null;

    try {
      // Try to fetch existing profile
      final profile = await fetchUserProfile(currentUserId!);
      if (profile != null) return profile;

      // Profile missing, create it
      _logger.i('Profile missing for user ${currentUserId!}, creating...');
      await createUserProfile(
        userId: currentUserId!,
        email: currentUser?.email ?? '',
      );

      // Return newly created profile
      return await fetchUserProfile(currentUserId!);
    } catch (e) {
      _logger.e('Ensure profile error: $e');
      return null;
    }
  }

  /// Workers a company admin can assign: the workers already on any of the
  /// admin's properties, plus crew members who joined with the admin's code.
  /// Add someone new with [findWorkerByEmail].
  Future<List<UserProfile>> fetchAssignableWorkers() async {
    final adminId = currentUserId;
    if (adminId == null) return [];
    final workers = await fetchTeamWorkers(adminId);
    // Crew members who joined with a code but aren't on a property yet.
    try {
      final crewRows = await _client
          .from(DbNames.profiles)
          .select()
          .eq('company_admin_id', adminId)
          .eq('role', 'worker');
      final knownIds = workers.map((w) => w.id).toSet();
      for (final row in crewRows as List) {
        final crew = UserProfile.fromJson(row as Map<String, dynamic>);
        if (knownIds.add(crew.id)) workers.add(crew);
      }
    } catch (e) {
      _logger.e('Fetch crew members error: $e');
    }
    return workers;
  }

  /// True when [worker] is in [adminId]'s crew, so the database lets the
  /// admin put them on a new property (migration 026).
  static bool isOwnCrew(UserProfile worker, String? adminId) =>
      adminId != null &&
      worker.role.toLowerCase() == 'worker' &&
      worker.companyAdminId == adminId;

  /// Look up a CoverTrack worker account by its exact email, for a company
  /// admin adding someone to a property. Returns null when no worker account
  /// uses that email. Needs migration 021 (ct_find_worker_by_email).
  Future<UserProfile?> findWorkerByEmail(String email) async {
    final trimmed = email.trim();
    if (trimmed.isEmpty) return null;
    try {
      final response = await _client.rpc(
        DbNames.findWorkerByEmail,
        params: {'worker_email': trimmed},
      );
      Map<String, dynamic>? row;
      if (response is List && response.isNotEmpty && response.first is Map) {
        row = Map<String, dynamic>.from(response.first as Map);
      } else if (response is Map) {
        row = Map<String, dynamic>.from(response);
      }
      if (row == null || row['id'] == null) return null;
      return UserProfile(
        id: row['id'].toString(),
        email: row['email']?.toString() ?? trimmed,
        role: row['role']?.toString() ?? 'worker',
        tier: 'hobbyist',
        createdAt: DateTime.now(),
      );
    } on PostgrestException catch (e) {
      _logger.e('Find worker by email error: ${e.message}');
      if (e.message.contains('company accounts only')) {
        throw Exception('Only company accounts can add workers.');
      }
      throw Exception("Couldn't look up that email. Check your connection and try again.");
    }
  }

  /// Turns on a plan during the free beta. The server only accepts the
  /// beta's plans and sets the role itself (migration 025,
  /// ct_set_beta_plan): Corporate makes you a company admin, other plans
  /// keep a crew member's role.
  Future<void> setBetaPlan(String tier) async {
    if (currentUserId == null) {
      throw Exception(_signedOutMessage);
    }

    try {
      final normalizedTier = UserProfile.normalizeTierValue(tier);
      await _client.rpc(
        DbNames.setBetaPlan,
        params: {'plan': normalizedTier},
      );
      _logger.i('Beta plan set to: $normalizedTier');
    } catch (e) {
      _logger.e('Set beta plan error: $e');
      rethrow;
    }
  }

  /// Makes a new join code for the signed-in company admin. It works for
  /// [crewCodeValidDays] days (migration 025, ct_create_crew_invite).
  Future<String> createCrewInvite() async {
    if (currentUserId == null) {
      throw Exception(_signedOutMessage);
    }
    try {
      final response = await _client.rpc(DbNames.createCrewInvite);
      final code = response?.toString() ?? '';
      if (code.isEmpty) throw Exception('No code came back.');
      return code;
    } on PostgrestException catch (e) {
      _logger.e('Create crew invite error: ${e.message}');
      if (e.message.contains('company accounts only')) {
        throw Exception('Only company admins can invite crew members.');
      }
      if (e.message.contains('Too many open invites')) {
        throw Exception(
            'You have 50 unused codes. Wait for some to be used or expire, then try again.');
      }
      throw Exception("Couldn't make a code. Check your connection and try again.");
    }
  }

  /// Joins the crew of the admin who made [code]. Returns the admin's name
  /// to show (their email). Throws when the code is wrong, used or expired
  /// (migration 025, ct_join_crew).
  Future<String> joinCrew(String code) async {
    if (currentUserId == null) {
      throw Exception(_signedOutMessage);
    }
    try {
      final response = await _client.rpc(
        DbNames.joinCrew,
        params: {'join_code': normalizeCrewCode(code)},
      );
      final name = response?.toString() ?? '';
      return name.isEmpty ? 'your company' : name;
    } on PostgrestException catch (e) {
      _logger.e('Join crew error: ${e.message}');
      throw Exception(e.message);
    }
  }

  Future<void> updateCurrentUserOverlapThreshold(double threshold) async {
    if (currentUserId == null) {
      throw Exception(_signedOutMessage);
    }

    try {
      await _client.from(DbNames.profiles).update({
        'overlap_threshold': threshold,
      }).eq('id', currentUserId!);
      _logger.i('Updated overlap threshold to: $threshold');
    } catch (e) {
      _logger.e('Update overlap threshold error: $e');
      rethrow;
    }
  }

  /// Mark first login as complete (set first_login = false)
  Future<void> markFirstLoginComplete() async {
    if (currentUserId == null) {
      throw Exception(_signedOutMessage);
    }

    try {
      await _client.from(DbNames.profiles).update({
        'first_login': false,
        'has_seen_onboarding': false,
      }).eq('id', currentUserId!);
      _logger.i('Marked first login complete for user: $currentUserId');
    } catch (e) {
      _logger.e('Mark first login complete error: $e');
      rethrow;
    }
  }

  Future<void> updateHasSeenOnboarding(bool shouldShow) async {
    if (currentUserId == null) {
      throw Exception(_signedOutMessage);
    }

    try {
      await _client.from(DbNames.profiles).update({
        'has_seen_onboarding': shouldShow,
      }).eq('id', currentUserId!);
      _logger.i('Updated has_seen_onboarding to: $shouldShow');
    } catch (e) {
      _logger.e('Update has_seen_onboarding error: $e');
      rethrow;
    }
  }

  // PROPERTIES (RLS: auth.uid() = owner_id for owners, or auth.uid() in assigned_to for workers)
  Future<List<Property>> fetchUserProperties(String userId,
      {required String userRole}) async {
    try {
      if (userRole == 'corporate_admin') {
        final response =
            await _client.from(DbNames.properties).select().eq('owner_id', userId);
        return (response as List)
            .map((p) => Property.fromJson(p as Map<String, dynamic>))
            .toList();
      } else if (userRole == 'worker') {
        // Workers only see properties assigned to them.
        try {
          final response = await _client
              .from(DbNames.properties)
              .select()
              .contains('assigned_to', [userId]);

          return (response as List)
              .map((p) => Property.fromJson(p as Map<String, dynamic>))
              .toList();
        } catch (_) {
          final response = await _client.from(DbNames.properties).select();
          return (response as List)
              .map((p) => Property.fromJson(p as Map<String, dynamic>))
              .where((p) => p.assignedTo.contains(userId))
              .toList();
        }
      } else {
        // Hobby/Solo/Large Land users see their own properties.
        final response =
            await _client.from(DbNames.properties).select().eq('owner_id', userId);
        return (response as List)
            .map((p) => Property.fromJson(p as Map<String, dynamic>))
            .toList();
      }
    } catch (e) {
      _logger.e('Fetch properties error: $e');
      rethrow;
    }
  }

  /// Recalculate and persist active_maps_count from owned properties.
  Future<int> syncCurrentUserActiveMapsCount() async {
    if (currentUserId == null) return 0;

    try {
      final mappedProperties = await _client
          .from(DbNames.properties)
          .select('id')
          .eq('owner_id', currentUserId!);

      final propertyCount = (mappedProperties as List).length;

      await _client.from(DbNames.profiles).update(
          {'active_maps_count': propertyCount}).eq('id', currentUserId!);

      return propertyCount;
    } catch (e) {
      _logger.e('Sync active maps count error: $e');
      return 0;
    }
  }

  Future<MapLimitCheckResult> checkUserCanAddMap({
    String? userId,
    bool refreshCount = false,
  }) async {
    final effectiveUserId = userId ?? currentUserId;
    if (effectiveUserId == null) {
      throw Exception(_signedOutMessage);
    }

    if (refreshCount && effectiveUserId == currentUserId) {
      await syncCurrentUserActiveMapsCount();
    }

    try {
      final response = await _client.rpc(DbNames.checkUserCanAddMap,
        params: {'user_id': effectiveUserId},
      );
      final parsed = _parseMapLimitRpcResponse(response);
      if (parsed != null) {
        _logMapLimitSnapshot(parsed);
        return parsed;
      }
      throw Exception('Empty map-limit response');
    } catch (e) {
      if (effectiveUserId == currentUserId) {
        try {
          final legacyResponse = await _client.rpc(DbNames.checkMapLimit);
          final parsed = _parseMapLimitRpcResponse(legacyResponse);
          if (parsed != null) {
            _logMapLimitSnapshot(parsed);
            return parsed;
          }
        } catch (_) {
          // Fall through to profile snapshot fallback.
        }
      }

      final profile = effectiveUserId == currentUserId
          ? await fetchCurrentUserProfile()
          : await fetchUserProfile(effectiveUserId);
      if (profile == null) {
        throw Exception('Unable to validate map limits.');
      }

      final propertyRows = await _client
          .from(DbNames.properties)
          .select('id')
          .eq('owner_id', effectiveUserId);

      final currentCount = (propertyRows as List).length;
      final max = profile.getMaxMaps();
      final allowed = max < 0 ? true : currentCount < max;
      final limitLabel = max < 0 ? 'Unlimited' : '$max';

      if (effectiveUserId == currentUserId) {
        await _client
            .from(DbNames.profiles)
            .update({'active_maps_count': currentCount}).eq('id', effectiveUserId);
      }

      final result = MapLimitCheckResult(
        allowed: allowed,
        activeCount: currentCount,
        maxMaps: max,
        tier: UserProfile.normalizeTierValue(profile.tier),
        message: allowed
            ? 'Map available ($currentCount/$limitLabel).'
            : mapLimitReachedMessage(currentCount, max),
      );
      _logMapLimitSnapshot(result);
      return result;
    }
  }

  Future<MapLimitCheckResult> checkCurrentUserMapLimit() async {
    return checkUserCanAddMap(refreshCount: true);
  }

  MapLimitCheckResult? _parseMapLimitRpcResponse(dynamic response) {
    Map<String, dynamic>? row;

    if (response is List && response.isNotEmpty) {
      final first = response.first;
      if (first is Map) {
        row = Map<String, dynamic>.from(first);
      }
    } else if (response is Map) {
      row = Map<String, dynamic>.from(response);
    }

    if (row == null) return null;

    final activeCount = (row['current_count'] as num?)?.toInt() ??
        (row['active_count'] as num?)?.toInt() ??
        (row['active_maps_count'] as num?)?.toInt() ??
        0;
    final maxMaps = (row['max_limit'] as num?)?.toInt() ??
        (row['max_maps'] as num?)?.toInt() ??
        1;
    final tier =
        UserProfile.normalizeTierValue(row['tier']?.toString() ?? 'hobbyist');
    final allowed = row['can_add'] as bool? ??
        row['allowed'] as bool? ??
        (maxMaps < 0 || activeCount < maxMaps);
    final limitLabel = maxMaps < 0 ? 'Unlimited' : '$maxMaps';

    return MapLimitCheckResult(
      allowed: allowed,
      activeCount: activeCount,
      maxMaps: maxMaps,
      tier: tier,
      message: row['message']?.toString() ??
          (allowed
              ? 'Map available ($activeCount/$limitLabel).'
              : mapLimitReachedMessage(activeCount, maxMaps)),
    );
  }

  void _logMapLimitSnapshot(MapLimitCheckResult result) {
    final limitLabel = result.maxMaps < 0 ? 'Unlimited' : '${result.maxMaps}';
    _logger.i('User tier: ${result.tier}, count: ${result.activeCount}/$limitLabel');
  }

  Future<Property?> fetchProperty(String propertyId) async {
    try {
      final response = await _client
          .from(DbNames.properties)
          .select()
          .eq('id', propertyId)
          .single();
      return Property.fromJson(response);
    } catch (e) {
      _logger.e('Fetch property error: $e');
      return null;
    }
  }

  Future<String> createProperty({
    required String name,
    String? address,
    required String ownerId,
    String? notes,
    Map<String, dynamic>? mapGeojson,
  }) async {
    final effectiveOwnerId = currentUserId ?? ownerId;
    if (currentUserId != null && ownerId != currentUserId) {
      _logger.w(
          'createProperty ownerId mismatch. Using authenticated user id instead.');
    }

    final limit = await checkCurrentUserMapLimit();
    if (!limit.allowed) {
      throw Exception(mapLimitReachedMessage(limit.activeCount, limit.maxMaps));
    }

    final payload = {
      'name': name,
      if (address != null && address.isNotEmpty) 'address': address,
      'owner_id': effectiveOwnerId,
      'notes': notes,
      'assigned_to': [],
      'map_geojson': mapGeojson,
      'created_at': DateTime.now().toUtc().toIso8601String(),
    };

    try {
      final response =
          await _client.from(DbNames.properties).insert(payload).select();
      _logger.i('Property created');
      await syncCurrentUserActiveMapsCount();
      return response[0]['id'] as String;
    } catch (e) {
      final message = e.toString().toLowerCase();
      if (message.contains("could not find the 'address' column")) {
        _logger.w(
            'Address column missing in properties table; retrying insert without it');
        final retryPayload = Map<String, dynamic>.from(payload);
        retryPayload.remove('address');
        final response =
            await _client.from(DbNames.properties).insert(retryPayload).select();
        _logger.i('Property created without address column');
        await syncCurrentUserActiveMapsCount();
        return response[0]['id'] as String;
      }

      _logger.e('Create property error: $e');
      rethrow;
    }
  }

  static const String _noPermissionMessage =
      "You don't have permission to change this property.";

  /// Runs an update on one property and throws a friendly error when no row
  /// changed. Without this, row level security turns a refused update into a
  /// silent success.
  Future<void> _updateOwnedProperty(
      String propertyId, Map<String, dynamic> data) async {
    final rows = await _client
        .from(DbNames.properties)
        .update(data)
        .eq('id', propertyId)
        .select('id');
    if ((rows as List).isEmpty) {
      throw Exception(_noPermissionMessage);
    }
  }

  Future<void> updateProperty(
      String propertyId, Map<String, dynamic> data) async {
    try {
      await _updateOwnedProperty(propertyId, data);
      _logger.i('Property updated: $propertyId');
    } catch (e) {
      _logger.e('Update property error: $e');
      rethrow;
    }
  }

  /// Delete a property and sync active maps count.
  Future<void> deleteProperty(String propertyId) async {
    try {
      final rows = await _client
          .from(DbNames.properties)
          .delete()
          .eq('id', propertyId)
          .select('id');
      if ((rows as List).isEmpty) {
        throw Exception(_noPermissionMessage);
      }
      _logger.i('Property deleted: $propertyId');
      await syncCurrentUserActiveMapsCount();
    } catch (e) {
      _logger.e('Delete property error: $e');
      rethrow;
    }
  }

  /// Update the assigned_to array for a property (assign workers)
  Future<void> updatePropertyAssignments({
    required String propertyId,
    required List<String> assignedTo,
  }) async {
    try {
      await _updateOwnedProperty(propertyId, {
        'assigned_to': assignedTo,
      });
      _logger.i(
          'Property assignments updated: $propertyId (${assignedTo.length} workers)');
    } on PostgrestException catch (e) {
      _logger.e('Update property assignments error: ${e.message}');
      if (e.message.contains('Only your own crew members')) {
        throw Exception(
            'Only your own crew members can be added. Send them a join code first.');
      }
      rethrow;
    } catch (e) {
      _logger.e('Update property assignments error: $e');
      rethrow;
    }
  }

  /// Update exclusion zones for a property. Also clears the recommended
  /// spray path, which was made for the old zones.
  Future<void> updateExclusionZones({
    required String propertyId,
    required List<Map<String, dynamic>> zones,
  }) async {
    try {
      await _updateOwnedProperty(propertyId, {
        'exclusion_zones': zones,
        'recommended_path': null,
      });
      _logger.i('Exclusion zones updated: $propertyId (${zones.length} zones)');
    } catch (e) {
      _logger.e('Update exclusion zones error: $e');
      rethrow;
    }
  }

  /// Update outer boundary polygon for a property. Also clears the
  /// recommended spray path, which was made for the old boundary.
  Future<void> updateOuterBoundary({
    required String propertyId,
    required Map<String, dynamic>? outerBoundary,
  }) async {
    try {
      await _updateOwnedProperty(propertyId, {
        'outer_boundary': outerBoundary,
        'recommended_path': null,
      });
      _logger.i('Outer boundary updated: $propertyId');
    } catch (e) {
      _logger.e('Update outer boundary error: $e');
      rethrow;
    }
  }

  /// Update recommended spray path (GeoJSON) for a property
  Future<void> updateRecommendedPath({
    required String propertyId,
    required Map<String, dynamic>? recommendedPath,
  }) async {
    try {
      await _updateOwnedProperty(propertyId, {
        'recommended_path': recommendedPath,
      });
      _logger.i('Recommended path updated: $propertyId');
    } catch (e) {
      _logger.e('Update recommended path error: $e');
      rethrow;
    }
  }

  /// Clear recommended spray path for a property
  Future<void> clearRecommendedPath({
    required String propertyId,
  }) async {
    return updateRecommendedPath(
      propertyId: propertyId,
      recommendedPath: null,
    );
  }

  // TRACKING SESSIONS (RLS: auth.uid() = user_id)
  Future<String> createTrackingSession({
    required String propertyId,
    required String userId,
    double? tankCapacityGallons,
    double? applicationRatePerAcre,
    String? applicationRateUnit,
    double? chemicalCostPerUnit,
    double? overlapThreshold,
  }) async {
    final fullPayload = {
      'property_id': propertyId,
      'user_id': userId,
      'start_time': DateTime.now().toUtc().toIso8601String(),
      'paths': [],
      'coverage_percent': null,
      'proof_pdf_url': null,
      'tank_capacity_gallons': tankCapacityGallons,
      'application_rate_per_acre': applicationRatePerAcre,
      'application_rate_unit': applicationRateUnit,
      'chemical_cost_per_unit': chemicalCostPerUnit,
      'overlap_threshold': overlapThreshold,
      'created_at': DateTime.now().toUtc().toIso8601String(),
    };

    final fallbackPayload = {
      'property_id': propertyId,
      'user_id': userId,
      'start_time': DateTime.now().toUtc().toIso8601String(),
      'paths': [],
      'coverage_percent': null,
      'proof_pdf_url': null,
      'created_at': DateTime.now().toUtc().toIso8601String(),
    };

    try {
      final response =
          await _client.from(DbNames.trackingSessions).insert(fullPayload).select();

      _logger.i('Tracking session created');
      return response[0]['id'] as String;
    } catch (e) {
      final msg = e.toString().toLowerCase();
      final likelySchemaMismatch = msg.contains('column') ||
          msg.contains('does not exist') ||
          msg.contains("could not find");

      if (likelySchemaMismatch) {
        try {
          final response = await _client
              .from(DbNames.trackingSessions)
              .insert(fallbackPayload)
              .select();
          _logger.w(
            'Tracking session created with fallback payload due to schema mismatch',
          );
          return response[0]['id'] as String;
        } catch (fallbackError) {
          _logger.e('Create tracking session fallback error: $fallbackError');
        }
      }

      _logger.e('Create tracking session error: $e');
      rethrow;
    }
  }

  Future<TrackingSession?> fetchTrackingSession(String sessionId) async {
    try {
      final response = await _client
          .from(DbNames.trackingSessions)
          .select()
          .eq('id', sessionId)
          .single();
      return TrackingSession.fromJson(response);
    } catch (e) {
      _logger.e('Fetch tracking session error: $e');
      return null;
    }
  }

  Future<List<TrackingSession>> fetchPropertySessions(String propertyId) async {
    try {
      final response = await _client
          .from(DbNames.trackingSessions)
          .select()
          .eq('property_id', propertyId)
          .order('start_time', ascending: false);

      return (response as List)
          .map((s) => TrackingSession.fromJson(s as Map<String, dynamic>))
          .toList();
    } catch (e) {
      _logger.e('Fetch property sessions error: $e');
      return [];
    }
  }

  Future<double?> fetchLatestPropertySwathWidthFeet(String propertyId) async {
    try {
      final response = await _client
          .from(DbNames.trackingSessions)
          .select('swath_width_feet')
          .eq('property_id', propertyId)
          .not('swath_width_feet', 'is', null)
          .order('start_time', ascending: false)
          .limit(1);

      if (response.isNotEmpty) {
        final value = response.first['swath_width_feet'];
        if (value is num) {
          return value.toDouble();
        }
      }
      return null;
    } catch (e) {
      _logger.e('Fetch latest swath width error: $e');
      return null;
    }
  }

  Future<void> completeTrackingSession({
    required String sessionId,
    required double coveragePercent,
    String? proofPdfUrl,
    String? rawGnssData,
    Map<String, dynamic>? extraData,
  }) async {
    try {
      final payload = <String, dynamic>{
        'end_time': DateTime.now().toUtc().toIso8601String(),
        'coverage_percent': coveragePercent,
        'proof_pdf_url': proofPdfUrl,
      };
      if (rawGnssData != null && rawGnssData.isNotEmpty) {
        payload['raw_gnss_data'] = rawGnssData;
      }
      if (extraData != null && extraData.isNotEmpty) {
        payload.addAll(extraData);
      }

      final rows = await _client
          .from(DbNames.trackingSessions)
          .update(payload)
          .eq('id', sessionId)
          .select('id');
      if ((rows as List).isEmpty) {
        throw Exception("This job couldn't be saved to your account.");
      }
      _logger.i('Tracking session completed: $sessionId');
    } catch (e) {
      _logger.e('Complete tracking session error: $e');
      rethrow;
    }
  }

  Future<void> updateSessionRawGnssData({
    required String sessionId,
    required String rawGnssData,
  }) async {
    try {
      await _client.from(DbNames.trackingSessions).update({
        'raw_gnss_data': rawGnssData,
      }).eq('id', sessionId);
      _logger.i('Session raw GNSS data updated: $sessionId');
    } catch (e) {
      _logger.e('Update session raw GNSS data error: $e');
      rethrow;
    }
  }

  /// Update proof_pdf_url for a tracking session after successful upload
  Future<void> updateSessionProofPdfUrl({
    required String sessionId,
    required String proofPdfUrl,
  }) async {
    try {
      final rows = await _client
          .from(DbNames.trackingSessions)
          .update({'proof_pdf_url': proofPdfUrl})
          .eq('id', sessionId)
          .select('id');
      // No row changed means the job isn't saved to this account (not
      // synced yet, or not this user's): don't report the PDF as saved.
      if ((rows as List).isEmpty) {
        throw Exception("This job isn't saved to your account yet.");
      }
      _logger.i('Session proof PDF URL updated: $sessionId');
    } catch (e) {
      _logger.e('Update session proof PDF URL error: $e');
      rethrow;
    }
  }

  Future<void> updateSessionPaths(
      String sessionId, List<TrackingPath> paths) async {
    try {
      await _client.from(DbNames.trackingSessions).update({
        'paths': paths.map((p) => p.toJson()).toList(),
      }).eq('id', sessionId);
    } catch (e) {
      _logger.e('Update session paths error: $e');
      rethrow;
    }
  }

  Future<void> updateSessionChecklistData({
    required String sessionId,
    required Map<String, dynamic> checklistData,
  }) async {
    try {
      await _client.from(DbNames.trackingSessions).update({
        'checklist_data': checklistData,
      }).eq('id', sessionId);
      _logger.i('Session checklist updated: $sessionId');
    } catch (e) {
      _logger.e('Update session checklist error: $e');
      rethrow;
    }
  }

  // ANALYTICS QUERIES

  /// Fetch sessions for a user within a date range (for personal/worker analytics)
  Future<List<TrackingSession>> fetchUserSessions(
    String userId, {
    required DateTime dateFrom,
    required DateTime dateTo,
  }) async {
    try {
      final rows = await fetchAllPages<dynamic>(
        (from, to) async => await _client
            .from(DbNames.trackingSessions)
            .select()
            .eq('user_id', userId)
            .gte('start_time', dateFrom.toUtc().toIso8601String())
            .lte('start_time', dateTo.toUtc().toIso8601String())
            .order('start_time', ascending: false)
            .order('id')
            .range(from, to) as List,
        idOf: (row) => (row as Map)['id'],
      );

      return rows
          .map((s) => TrackingSession.fromJson(s as Map<String, dynamic>))
          .toList();
    } catch (e) {
      _logger.e('Fetch user sessions analytics error: $e');
      rethrow;
    }
  }

  /// Jobs recorded on a company admin's properties within a date range,
  /// grouped by the worker who recorded them (the admin's own jobs included).
  /// Needs migration 021, which lets owners read jobs on their properties.
  Future<Map<String, List<TrackingSession>>> fetchTeamSessions(
    String adminId, {
    required DateTime dateFrom,
    required DateTime dateTo,
  }) async {
    try {
      final properties = await _client
          .from(DbNames.properties)
          .select('id')
          .eq('owner_id', adminId);
      final propertyIds = [
        for (final prop in properties as List) prop['id'].toString(),
      ];
      if (propertyIds.isEmpty) return {};

      final rows = await fetchAllPages<dynamic>(
        (from, to) async => await _client
            .from(DbNames.trackingSessions)
            .select()
            .inFilter('property_id', propertyIds)
            .gte('start_time', dateFrom.toUtc().toIso8601String())
            .lte('start_time', dateTo.toUtc().toIso8601String())
            .order('start_time', ascending: false)
            .order('id')
            .range(from, to) as List,
        idOf: (row) => (row as Map)['id'],
      );

      final Map<String, List<TrackingSession>> teamSessions = {};
      for (final row in rows) {
        final session = TrackingSession.fromJson(row as Map<String, dynamic>);
        teamSessions.putIfAbsent(session.userId, () => []).add(session);
      }
      return teamSessions;
    } catch (e) {
      _logger.e('Fetch team sessions analytics error: $e');
      rethrow;
    }
  }

  /// Fetch worker profiles for a corporate admin's team
  Future<List<UserProfile>> fetchTeamWorkers(String adminId) async {
    try {
      // Get all properties owned by admin
      final properties = await _client
          .from(DbNames.properties)
          .select('assigned_to')
          .eq('owner_id', adminId);

      final Set<String> workerIds = {};
      for (final prop in properties as List) {
        final assigned = prop['assigned_to'] as List? ?? [];
        workerIds.addAll(assigned.cast<String>());
      }

      if (workerIds.isEmpty) return [];

      // Fetch profiles for these workers
      final profiles = await _client
          .from(DbNames.profiles)
          .select()
          .inFilter('id', workerIds.toList());

      return (profiles as List)
          .map((p) => UserProfile.fromJson(p as Map<String, dynamic>))
          .toList();
    } catch (e) {
      _logger.e('Fetch team workers error: $e');
      rethrow;
    }
  }

  /// Get count of maps for billing (corporate admin)
  Future<int> fetchMapsCount(String adminId) async {
    try {
      final response =
          await _client.from(DbNames.properties).select('id').eq('owner_id', adminId);

      return (response as List).length;
    } catch (e) {
      _logger.e('Fetch maps count error: $e');
      return 0;
    }
  }
}







