import 'package:flutter_test/flutter_test.dart';
import 'package:covertrack/services/storage_service.dart';

void main() {
  group('StorageService references', () {
    test('recognises ct-storage references', () {
      expect(
        StorageService.isStorageRef('ct-storage:proof-pdfs/proof_a_b_1.pdf'),
        isTrue,
      );
      expect(StorageService.isStorageRef('https://example.com/file.pdf'), isFalse);
      expect(StorageService.isStorageRef(null), isFalse);
      expect(StorageService.isStorageRef(''), isFalse);
    });

    test('openableUrl passes older plain links through unchanged', () async {
      const oldLink = 'https://example.com/storage/v1/object/sign/x.pdf?token=abc';
      expect(await StorageService.openableUrl(oldLink), oldLink);
    });

    test('openableUrl returns null for empty values', () async {
      expect(await StorageService.openableUrl(''), isNull);
      expect(await StorageService.openableUrl('   '), isNull);
      expect(await StorageService.openableUrl('ct-storage:'), isNull);
    });
  });
}
