import 'package:covertrack/services/offline_session_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

void main() {
  group('offline sync payload', () {
    test('keeps known job columns and drops anything else', () {
      final payload = OfflineSessionService.supabasePayloadFor({
        'id': 's1',
        'property_id': 'p1',
        'coverage_percent': 92.5,
        'retry_count': 3,
        'local_only_flag': true,
      });
      expect(payload, {
        'id': 's1',
        'property_id': 'p1',
        'coverage_percent': 92.5,
      });
    });

    test(
        'a missing checklist, proof PDF or GNSS log never clears the saved one',
        () {
      final payload = OfflineSessionService.supabasePayloadFor({
        'id': 's1',
        'checklist_data': null,
        'proof_pdf_url': null,
        'raw_gnss_data': null,
        'end_time': null,
      });
      expect(payload.containsKey('checklist_data'), isFalse);
      expect(payload.containsKey('proof_pdf_url'), isFalse);
      expect(payload.containsKey('raw_gnss_data'), isFalse);
      // Other columns still send their null.
      expect(payload.containsKey('end_time'), isTrue);
    });

    test('active time is sent, and older queued jobs use elapsed_seconds', () {
      expect(
        OfflineSessionService.supabasePayloadFor(
            {'id': 's1', 'active_seconds': 1200})['active_seconds'],
        1200,
      );
      expect(
        OfflineSessionService.supabasePayloadFor(
            {'id': 's1', 'elapsed_seconds': 900})['active_seconds'],
        900,
      );
    });

    test('a checklist that is present is sent', () {
      final payload = OfflineSessionService.supabasePayloadFor({
        'id': 's1',
        'checklist_data': {
          'job_summary_notes': 'Gate locked, sprayed back lot'
        },
      });
      expect(payload['checklist_data'], {
        'job_summary_notes': 'Gate locked, sprayed back lot',
      });
    });
  });

  group('access denied sync errors', () {
    test('row level security refusals are access denied', () {
      expect(
        OfflineSessionService.isAccessDeniedError(const PostgrestException(
          message:
              'new row violates row-level security policy for table "ct_tracking_sessions"',
          code: '42501',
        )),
        isTrue,
      );
      expect(
        OfflineSessionService.isAccessDeniedError(
            const PostgrestException(message: 'denied', code: '42501')),
        isTrue,
      );
      expect(
        OfflineSessionService.isAccessDeniedError(
            Exception('permission denied for table ct_tracking_sessions')),
        isTrue,
      );
    });

    test('network and schema errors are not access denied', () {
      expect(
        OfflineSessionService.isAccessDeniedError(
            Exception('SocketException: Failed host lookup')),
        isFalse,
      );
      expect(
        OfflineSessionService.isAccessDeniedError(const PostgrestException(
          message: 'column "active_seconds" does not exist',
          code: '42703',
        )),
        isFalse,
      );
    });
  });
}
