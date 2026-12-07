import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:logger/logger.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import 'supabase_service.dart';
import '../constants/db_names.dart';

class OfflineSyncReport {
  const OfflineSyncReport({
    required this.syncedCount,
    required this.pendingCount,
    required this.failedCount,
    required this.attemptedCount,
  });

  final int syncedCount;
  final int pendingCount;
  final int failedCount;
  final int attemptedCount;
}

class OfflineSessionService {
  OfflineSessionService._internal();
  static final OfflineSessionService _instance =
      OfflineSessionService._internal();
  factory OfflineSessionService() => _instance;

  static const String _legacyPendingSessionsKey =
      'pending_tracking_sessions_v1';
  static const String _boxName = 'offline_tracking_sessions_v2';
  // Ids of jobs abandoned while the server couldn't be reached. Their local
  // copy is hidden and kept until the server row is cleared.
  static const String _abandonPendingKey = 'abandon_pending_session_ids_v1';
  // Who abandoned each job, so another account on this phone never clears
  // (and wrongly drops) a marker it can't act on.
  static const String _abandonOwnersKey = 'abandon_pending_owners_v1';
  static const int _maxRetries = 3;

  /// failure_reason on a failed job whose property the user can no longer
  /// reach (for example a worker who was unassigned before it synced).
  static const String noAccessFailureReason = 'no_access';

  final Logger _logger = Logger();
  Future<void> _writeLock = Future.value();
  bool _isInitialized = false;
  Box<Map>? _box;

  Future<void> initialize() async {
    if (_isInitialized) return;
    await Hive.initFlutter();
    _box = await Hive.openBox<Map>(_boxName);
    await _migrateLegacySharedPrefsData();
    _isInitialized = true;
  }

  Future<T> _withWriteLock<T>(Future<T> Function() action) {
    final completer = Completer<T>();

    _writeLock = _writeLock.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });

    return completer.future;
  }

  Future<void> _ensureInitialized() async {
    if (_isInitialized && _box != null) return;
    await initialize();
  }

  /// Unsynced local jobs, newest first. With [userId], only that user's
  /// jobs (a shared phone can hold drafts from several accounts). Jobs
  /// abandoned while offline are never returned.
  Future<List<Map<String, dynamic>>> getPendingSessions(
      {String? userId}) async {
    await _ensureInitialized();

    try {
      final abandoned = await getAbandonPendingIds();
      final entries = _allEntries();
      final unsynced = entries
          .where((entry) => _statusOf(entry) != 'synced')
          .where((entry) => !abandoned.contains(_idOf(entry)))
          .map(_payloadOf)
          .where((payload) => userId == null || belongsToUser(payload, userId))
          .toList();

      unsynced.sort((a, b) {
        final aQueued = DateTime.tryParse(a['queued_at']?.toString() ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0);
        final bQueued = DateTime.tryParse(b['queued_at']?.toString() ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0);
        return bQueued.compareTo(aQueued);
      });

      return unsynced;
    } catch (e) {
      _logger.e('Read pending sessions error: $e');
      return const [];
    }
  }

  /// With [userId], only that user's jobs are counted.
  Future<int> getPendingCount({String? userId}) async {
    await _ensureInitialized();
    final abandoned = await getAbandonPendingIds();
    // Unfinished drafts (a job still being tracked, or one left after a
    // crash) are kept for recovery but never synced, so they don't count.
    return _allEntries().where((entry) {
      if (_statusOf(entry) != 'queued') return false;
      if (abandoned.contains(_idOf(entry))) return false;
      final payload = _payloadOf(entry);
      if (userId != null && !belongsToUser(payload, userId)) return false;
      final isCompleted = payload['is_completed'];
      return !(isCompleted is bool && !isCompleted);
    }).length;
  }

  /// With [userId], only that user's jobs are counted.
  Future<int> getFailedCount({String? userId}) async {
    await _ensureInitialized();
    final abandoned = await getAbandonPendingIds();
    return _allEntries()
        .where((entry) =>
            _statusOf(entry) == 'failed' &&
            !abandoned.contains(_idOf(entry)) &&
            (userId == null || belongsToUser(_payloadOf(entry), userId)))
        .length;
  }

  /// Failed jobs that were refused because the user no longer has access to
  /// the property. Retrying only helps once someone reassigns it.
  Future<int> getNoAccessFailedCount({String? userId}) async {
    await _ensureInitialized();
    return _allEntries()
        .where((entry) =>
            _statusOf(entry) == 'failed' &&
            entry['failure_reason'] == noAccessFailureReason &&
            (userId == null || belongsToUser(_payloadOf(entry), userId)))
        .length;
  }

  /// Re-queue failed sessions (only [userId]'s when given) so they are
  /// retried on the next sync.
  Future<int> retryFailedSessions({String? userId}) async {
    return _withWriteLock(() async {
      await _ensureInitialized();
      final failed = _allEntries()
          .where((entry) =>
              _statusOf(entry) == 'failed' &&
              (userId == null || belongsToUser(_payloadOf(entry), userId)))
          .toList();

      for (final record in failed) {
        final sessionId = _idOf(record);
        if (sessionId == null) continue;
        await _box!.put(sessionId, {
          ...record,
          'status': 'queued',
          'retry_count': 0,
          'failure_reason': null,
          'updated_at': DateTime.now().toIso8601String(),
        });
      }
      return failed.length;
    });
  }

  Future<void> enqueueSession(Map<String, dynamic> sessionPayload) async {
    await _withWriteLock(() async {
      await _ensureInitialized();

      final payload = Map<String, dynamic>.from(sessionPayload);
      final nowIso = DateTime.now().toIso8601String();
      payload['queued_at'] ??= nowIso;

      final sessionId = payload['id']?.toString();
      if (sessionId == null || sessionId.isEmpty) {
        _logger.w('Skipping enqueue with missing session id.');
        return;
      }

      final existing = _box!.get(sessionId);
      final existingRecord =
          existing is Map ? Map<String, dynamic>.from(existing) : null;
      final existingRetry =
          (existingRecord?['retry_count'] as num?)?.toInt() ?? 0;
      final existingQueuedAt =
          existingRecord?['queued_at']?.toString() ?? payload['queued_at'];

      final record = <String, dynamic>{
        'id': sessionId,
        'status': 'queued',
        'retry_count': existingRetry,
        'queued_at': existingQueuedAt,
        'last_error': null,
        'last_attempt_at': null,
        'updated_at': nowIso,
        'payload': payload,
      };

      await _box!.put(sessionId, record);
    });
  }

  Future<void> removePendingSession(String sessionId) async {
    await _withWriteLock(() async {
      await _ensureInitialized();
      await _box!.delete(sessionId);
    });
  }

  /// True when a local job was saved by [userId].
  @visibleForTesting
  static bool belongsToUser(Map<String, dynamic> payload, String? userId) {
    if (userId == null || userId.isEmpty) return false;
    return payload['user_id']?.toString() == userId;
  }

  /// Removes an abandoned job from the server: deletes the row, or if that
  /// isn't allowed, closes it out so it doesn't stay in progress. Returns
  /// false only when the server couldn't be reached (both calls failed).
  @visibleForTesting
  static Future<bool> clearAbandonedJob({
    required Future<List<dynamic>> Function() delete,
    required Future<void> Function() closeOut,
  }) async {
    try {
      final rows = await delete();
      if (rows.isNotEmpty) return true;
    } catch (_) {
      // Fall through to the close out below.
    }
    try {
      await closeOut();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _clearAbandonedJobOnServer(
    SupabaseService supabase,
    String sessionId,
  ) {
    return clearAbandonedJob(
      delete: () async => await supabase.client
          .from(DbNames.trackingSessions)
          .delete()
          .eq('id', sessionId)
          .select('id'),
      closeOut: () async {
        await supabase.client.from(DbNames.trackingSessions).update({
          'end_time': DateTime.now().toUtc().toIso8601String(),
          'partial_completion_reason': 'abandoned',
        }).eq('id', sessionId);
      },
    );
  }

  /// Abandons a job. The local copy is removed only once the server row is
  /// cleared. Returns false when the server couldn't be reached: the job is
  /// then hidden on this phone and cleared by a later sync.
  Future<bool> abandonSession(SupabaseService supabase, String sessionId) async {
    await _ensureInitialized();
    // Mark first so a crash before the server answers still hides the job.
    final ownerId = supabase.currentUserId;
    await _withWriteLock(() =>
        _setAbandonPending(sessionId, pending: true, ownerId: ownerId));
    final cleared = await _clearAbandonedJobOnServer(supabase, sessionId);
    if (!cleared) return false;
    await _withWriteLock(() async {
      await _box!.delete(sessionId);
      await _setAbandonPending(sessionId, pending: false);
    });
    return true;
  }

  Future<Set<String>> getAbandonPendingIds() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getStringList(_abandonPendingKey) ?? const <String>[])
          .toSet();
    } catch (e) {
      _logger.w('Read abandoned jobs error: $e');
      return <String>{};
    }
  }

  /// Jobs abandoned offline that still need clearing from the server. With
  /// [userId], only that user's (a job with no local copy left counts).
  Future<int> getAbandonPendingCount({String? userId}) async {
    await _ensureInitialized();
    final ids = await getAbandonPendingIds();
    final owners = await _abandonOwners();
    return ids.where((id) => _abandonedJobIsFor(id, userId, owners)).length;
  }

  bool _abandonedJobIsFor(
      String sessionId, String? userId, Map<String, String> owners) {
    if (userId == null) return true;
    final record = _box?.get(sessionId);
    if (record is Map) {
      return belongsToUser(
          _payloadOf(Map<String, dynamic>.from(record)), userId);
    }
    return abandonedOwnerMatches(owners[sessionId], userId);
  }

  /// A job abandoned with no local copy left belongs to whoever abandoned
  /// it. Markers saved before owners were kept count for anyone.
  @visibleForTesting
  static bool abandonedOwnerMatches(String? ownerId, String userId) =>
      ownerId == null || ownerId.isEmpty || ownerId == userId;

  Future<Map<String, String>> _abandonOwners() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_abandonOwnersKey);
      if (raw == null || raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return {
        for (final e in decoded.entries) e.key.toString(): e.value.toString(),
      };
    } catch (e) {
      _logger.w('Read abandoned job owners error: $e');
      return {};
    }
  }

  Future<void> _setAbandonPending(String sessionId,
      {required bool pending, String? ownerId}) async {
    final prefs = await SharedPreferences.getInstance();
    final ids = (prefs.getStringList(_abandonPendingKey) ?? const <String>[])
        .toSet();
    final owners = await _abandonOwners();
    if (pending) {
      ids.add(sessionId);
      if (ownerId != null && ownerId.isNotEmpty) owners[sessionId] = ownerId;
    } else {
      ids.remove(sessionId);
      owners.remove(sessionId);
    }
    await prefs.setStringList(_abandonPendingKey, ids.toList());
    await prefs.setString(_abandonOwnersKey, jsonEncode(owners));
  }

  /// Clears jobs that were abandoned while offline. Runs inside the write
  /// lock. Only the signed in user's jobs are tried, since another account
  /// can't clear them and would wrongly drop the marker.
  Future<void> _retryAbandonedJobs(SupabaseService supabase) async {
    final ids = await getAbandonPendingIds();
    final userId = supabase.currentUserId;
    if (ids.isEmpty || userId == null) return;
    final owners = await _abandonOwners();
    for (final sessionId in ids) {
      if (!_abandonedJobIsFor(sessionId, userId, owners)) continue;
      try {
        if (!await _clearAbandonedJobOnServer(supabase, sessionId)) continue;
        await _box!.delete(sessionId);
        await _setAbandonPending(sessionId, pending: false);
      } catch (e) {
        _logger.w('Clearing abandoned job $sessionId failed: $e');
      }
    }
  }

  Future<OfflineSyncReport> syncPendingSessionsWithReport(
    SupabaseService supabase, {
    bool includeFailed = false,
    String? skipSessionId,
  }) async {
    return _withWriteLock(() async {
      await _ensureInitialized();
      // Only the signed in user's jobs: the server refuses anyone else's,
      // which would wrongly mark them as "no access".
      final userId = supabase.currentUserId;
      if (userId == null) {
        return OfflineSyncReport(
          syncedCount: 0,
          pendingCount: 0,
          failedCount: 0,
          attemptedCount: 0,
        );
      }
      await _retryAbandonedJobs(supabase);
      final abandoned = await getAbandonPendingIds();
      final records = _allEntries();

      final syncable = records.where((entry) {
        if (!belongsToUser(_payloadOf(entry), userId)) return false;
        final status = _statusOf(entry);
        if (status == 'synced') return false;
        if (!includeFailed && status == 'failed') return false;
        // An abandoned job is never sent to the server as a job.
        if (abandoned.contains(_idOf(entry))) return false;

        // Never auto-sync in-progress (draft) sessions.  An entry with
        // is_completed=false means tracking is still ongoing — pushing it to
        // Supabase would create a partial record and discard the local draft.
        final payloadMap = _payloadOf(entry);
        final isCompleted = payloadMap['is_completed'];
        if (isCompleted is bool && !isCompleted) return false;

        // Also skip the explicitly provided session ID (e.g. the currently
        // active session on the tracking screen).
        if (skipSessionId != null && skipSessionId.isNotEmpty) {
          final entryId = _idOf(entry);
          if (entryId == skipSessionId) return false;
        }

        return true;
      }).toList();

      if (syncable.isEmpty) {
        return OfflineSyncReport(
          syncedCount: 0,
          pendingCount: await getPendingCount(userId: userId),
          failedCount: await getFailedCount(userId: userId),
          attemptedCount: 0,
        );
      }

      syncable.sort((a, b) {
        final aPayload = _payloadOf(a);
        final bPayload = _payloadOf(b);
        final aQueued =
            DateTime.tryParse(aPayload['queued_at']?.toString() ?? '') ??
                DateTime.fromMillisecondsSinceEpoch(0);
        final bQueued =
            DateTime.tryParse(bPayload['queued_at']?.toString() ?? '') ??
                DateTime.fromMillisecondsSinceEpoch(0);
        return aQueued.compareTo(bQueued);
      });

      var synced = 0;
      final attemptAt = DateTime.now().toIso8601String();

      for (final record in syncable) {
        final sessionId = _idOf(record);
        if (sessionId == null || sessionId.isEmpty) continue;

        final retryCount = (record['retry_count'] as num?)?.toInt() ?? 0;
        final payload = _toSupabasePayload(_payloadOf(record));

        try {
          await supabase.client
              .from(DbNames.trackingSessions)
              .upsert(payload, onConflict: 'id');
          await _box!.delete(sessionId);
          synced++;
        } catch (e) {
          if (isAccessDeniedError(e)) {
            // The server refused this job for this user (row level security),
            // usually because they were unassigned from the property. Retrying
            // won't help until it is reassigned, so fail it now with a reason
            // the dashboard can explain.
            await _box!.put(sessionId, {
              ...record,
              'status': 'failed',
              'retry_count': retryCount + 1,
              'failure_reason': noAccessFailureReason,
              'last_error': e.toString(),
              'last_attempt_at': attemptAt,
              'updated_at': DateTime.now().toIso8601String(),
            });
            _logger.w('Pending session $sessionId refused: no access. error=$e');
            continue;
          }

          final sourcePayload = _payloadOf(record);
          if (_isLikelySchemaMismatch(e)) {
            try {
              final fallback = _toLegacySupabasePayload(sourcePayload);
              await supabase.client
                  .from(DbNames.trackingSessions)
                  .upsert(fallback, onConflict: 'id');
              await _box!.delete(sessionId);
              synced++;
              _logger.w(
                'Synced pending session $sessionId with legacy payload due to schema mismatch.',
              );
              continue;
            } catch (fallbackError) {
              _logger.w(
                'Legacy payload sync fallback failed for $sessionId: $fallbackError',
              );
            }
          }

          final nextRetry = retryCount + 1;
          final nextStatus = nextRetry >= _maxRetries ? 'failed' : 'queued';
          await _box!.put(sessionId, {
            ...record,
            'status': nextStatus,
            'retry_count': nextRetry,
            'failure_reason': null,
            'last_error': e.toString(),
            'last_attempt_at': attemptAt,
            'updated_at': DateTime.now().toIso8601String(),
          });
          _logger.w(
            'Pending session sync failed for $sessionId. retry=$nextRetry status=$nextStatus error=$e',
          );
        }
      }

      return OfflineSyncReport(
        syncedCount: synced,
        pendingCount: await getPendingCount(userId: userId),
        failedCount: await getFailedCount(userId: userId),
        attemptedCount: syncable.length,
      );
    });
  }

  Future<int> syncPendingSessions(
    SupabaseService supabase, {
    bool includeFailed = false,
    String? skipSessionId,
  }) async {
    final report = await syncPendingSessionsWithReport(
      supabase,
      includeFailed: includeFailed,
      skipSessionId: skipSessionId,
    );
    return report.syncedCount;
  }

  List<Map<String, dynamic>> _allEntries() {
    final box = _box;
    if (box == null) return const [];

    return box.toMap().entries.map((entry) {
      final value = Map<String, dynamic>.from(entry.value);
      value['id'] ??= entry.key.toString();
      return value;
    }).toList();
  }

  String _statusOf(Map<String, dynamic> entry) {
    return entry['status']?.toString() ?? 'queued';
  }

  String? _idOf(Map<String, dynamic> entry) {
    final direct = entry['id']?.toString();
    if (direct != null && direct.isNotEmpty) return direct;

    final payload = entry['payload'];
    if (payload is Map) {
      final nested = payload['id']?.toString();
      if (nested != null && nested.isNotEmpty) return nested;
    }

    return null;
  }

  Map<String, dynamic> _payloadOf(Map<String, dynamic> entry) {
    final payload = entry['payload'];
    if (payload is Map) {
      final normalized = Map<String, dynamic>.from(payload);
      normalized['queued_at'] ??= entry['queued_at'];
      return normalized;
    }

    return {
      ...entry,
      'queued_at': entry['queued_at'],
    };
  }

  Future<void> _migrateLegacySharedPrefsData() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_legacyPendingSessionsKey);
      if (raw == null || raw.isEmpty) return;

      final decoded = jsonDecode(raw);
      if (decoded is! List) return;

      final nowIso = DateTime.now().toIso8601String();
      for (final item in decoded.whereType<Map>()) {
        final payload = Map<String, dynamic>.from(item);
        final sessionId = payload['id']?.toString();
        if (sessionId == null || sessionId.isEmpty) continue;

        final record = <String, dynamic>{
          'id': sessionId,
          'status': 'queued',
          'retry_count': 0,
          'queued_at': payload['queued_at'] ?? nowIso,
          'last_error': null,
          'last_attempt_at': null,
          'updated_at': nowIso,
          'payload': payload,
        };

        await _box!.put(sessionId, record);
      }

      await prefs.remove(_legacyPendingSessionsKey);
    } catch (e) {
      _logger.w('Legacy offline queue migration failed: $e');
    }
  }

  Map<String, dynamic> _toSupabasePayload(Map<String, dynamic> source) =>
      supabasePayloadFor(source);

  /// The columns of a queued job that are sent to Supabase when it syncs.
  @visibleForTesting
  static Map<String, dynamic> supabasePayloadFor(Map<String, dynamic> source) {
    const allowed = {
      'id',
      'property_id',
      'user_id',
      'start_time',
      'end_time',
      'coverage_percent',
      'paths',
      'proof_pdf_url',
      'created_at',
      'raw_gnss_data',
      'swath_width_feet',
      'tank_capacity_gallons',
      'application_rate_per_acre',
      'application_rate_unit',
      'chemical_cost_per_unit',
      'overlap_percent',
      'overlap_savings_estimate',
      'overlap_threshold',
      'partial_completion_reason',
      'checklist_data',
      'active_seconds',
    };

    final result = <String, dynamic>{};
    for (final entry in source.entries) {
      if (!allowed.contains(entry.key)) continue;
      // A null here would wipe a value the server already has (a stored
      // proof PDF or raw GNSS data) when this upsert updates the row.
      if (entry.value == null && _keepServerValueWhenNull.contains(entry.key)) {
        continue;
      }
      result[entry.key] = entry.value;
    }

    // Jobs queued by an older version only carry elapsed_seconds (the same
    // active time, pauses left out).
    final elapsed = source['elapsed_seconds'];
    if (result['active_seconds'] == null && elapsed is num && elapsed >= 0) {
      result['active_seconds'] = elapsed.toInt();
    }

    return result;
  }

  /// Columns that are set on the server after a job is saved and must not be
  /// cleared by a queued copy that doesn't have them.
  static const Set<String> _keepServerValueWhenNull = {
    'proof_pdf_url',
    'raw_gnss_data',
    // Job notes and the photo link are added to the saved job after it is
    // stored, so a queued copy made before that must not clear them.
    'checklist_data',
  };

  /// True when the server refused a write because of row level security or
  /// a missing permission (Postgres code 42501), not because of the network.
  static bool isAccessDeniedError(Object error) {
    if (error is PostgrestException && error.code == '42501') return true;
    final message = error.toString().toLowerCase();
    return message.contains('row-level security') ||
        message.contains('row level security') ||
        message.contains('permission denied');
  }

  bool _isLikelySchemaMismatch(Object error) {
    final message = error.toString().toLowerCase();
    return message.contains('column') ||
        message.contains('does not exist') ||
        message.contains('could not find');
  }

  Map<String, dynamic> _toLegacySupabasePayload(Map<String, dynamic> source) {
    const legacyAllowed = {
      'id',
      'property_id',
      'user_id',
      'start_time',
      'end_time',
      'coverage_percent',
      'paths',
      'proof_pdf_url',
      'created_at',
    };

    final result = <String, dynamic>{};
    for (final entry in source.entries) {
      if (!legacyAllowed.contains(entry.key)) continue;
      if (entry.value == null && _keepServerValueWhenNull.contains(entry.key)) {
        continue;
      }
      result[entry.key] = entry.value;
    }

    return result;
  }
}
