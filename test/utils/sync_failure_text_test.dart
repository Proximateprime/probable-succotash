import 'package:covertrack/utils/sync_failure_text.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('noAccessSyncText', () {
    test('says nothing when no job lost access', () {
      expect(noAccessSyncText(0), isNull);
      expect(noAccessSyncText(-1), isNull);
    });

    test('one job asks for the property to be reassigned', () {
      expect(
        noAccessSyncText(1),
        'You no longer have access to this property. '
        'Ask your company admin to reassign it, then tap Retry failed.',
      );
    });

    test('several jobs give the count', () {
      final text = noAccessSyncText(3)!;
      expect(text, contains('3 jobs'));
      expect(text, contains('reassign them'));
    });

    test('has no dashes', () {
      expect(noAccessSyncText(1), isNot(contains('-')));
      expect(noAccessSyncText(2), isNot(contains('-')));
    });
  });
}
