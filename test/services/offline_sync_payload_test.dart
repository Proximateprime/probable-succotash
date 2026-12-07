import 'package:covertrack/services/offline_session_service.dart';
import 'package:flutter_test/flutter_test.dart';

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
}
