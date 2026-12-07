import 'package:covertrack/services/offline_session_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('local jobs on a shared phone', () {
    test('a job belongs only to the account that saved it', () {
      final job = {'id': 's1', 'user_id': 'user-a'};
      expect(OfflineSessionService.belongsToUser(job, 'user-a'), isTrue);
      expect(OfflineSessionService.belongsToUser(job, 'user-b'), isFalse);
    });

    test('a job with no owner, or no one signed in, matches no one', () {
      expect(
          OfflineSessionService.belongsToUser({'id': 's1'}, 'user-a'), isFalse);
      expect(
          OfflineSessionService.belongsToUser(
              {'id': 's1', 'user_id': 'user-a'}, null),
          isFalse);
      expect(
          OfflineSessionService.belongsToUser(
              {'id': 's1', 'user_id': ''}, ''),
          isFalse);
    });
  });

  group('clearing an abandoned job from the server', () {
    test('a successful delete is enough', () async {
      var closedOut = false;
      final cleared = await OfflineSessionService.clearAbandonedJob(
        delete: () async => [
          {'id': 's1'}
        ],
        closeOut: () async => closedOut = true,
      );
      expect(cleared, isTrue);
      expect(closedOut, isFalse);
    });

    test('closes the job out when the delete removes nothing', () async {
      var closedOut = false;
      final cleared = await OfflineSessionService.clearAbandonedJob(
        delete: () async => [],
        closeOut: () async => closedOut = true,
      );
      expect(cleared, isTrue);
      expect(closedOut, isTrue);
    });

    test('closes the job out when the delete is refused', () async {
      final cleared = await OfflineSessionService.clearAbandonedJob(
        delete: () async => throw Exception('not allowed'),
        closeOut: () async {},
      );
      expect(cleared, isTrue);
    });

    test('reports not cleared when the server cannot be reached', () async {
      final cleared = await OfflineSessionService.clearAbandonedJob(
        delete: () async => throw Exception('offline'),
        closeOut: () async => throw Exception('offline'),
      );
      expect(cleared, isFalse);
    });
  });

  group('abandoned job with no local copy', () {
    test('belongs to whoever abandoned it', () {
      expect(OfflineSessionService.abandonedOwnerMatches('a', 'a'), isTrue);
      expect(OfflineSessionService.abandonedOwnerMatches('a', 'b'), isFalse);
    });

    test('an older marker with no owner counts for anyone', () {
      expect(OfflineSessionService.abandonedOwnerMatches(null, 'b'), isTrue);
      expect(OfflineSessionService.abandonedOwnerMatches('', 'b'), isTrue);
    });
  });
}
