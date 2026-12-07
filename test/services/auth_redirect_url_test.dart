import 'package:covertrack/constants/db_names.dart';
import 'package:covertrack/services/supabase_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SupabaseService.authRedirectUrl', () {
    test('drops the hash route and query from the page address', () {
      final url = SupabaseService.authRedirectUrl(
        Uri.parse('https://example.github.io/covertrack/?x=1#/login'),
      );
      expect(url, 'https://example.github.io/covertrack/');
    });

    test('keeps an explicit port for local runs', () {
      final url = SupabaseService.authRedirectUrl(
        Uri.parse('http://localhost:5173/#/'),
      );
      expect(url, 'http://localhost:5173/');
    });
  });

  test('every shared-project name carries the CoverTrack prefix', () {
    const names = [
      DbNames.profiles,
      DbNames.properties,
      DbNames.trackingSessions,
      DbNames.bugReports,
      DbNames.incrementActiveMaps,
      DbNames.checkMapLimit,
      DbNames.checkUserCanAddMap,
      DbNames.findWorkerByEmail,
    ];
    for (final n in names) {
      expect(n.startsWith('ct_'), isTrue, reason: n);
    }
    expect(DbNames.proofPdfsBucket.startsWith('ct-'), isTrue);
    expect(DbNames.orthomosaicsBucket.startsWith('ct-'), isTrue);
  });
}
