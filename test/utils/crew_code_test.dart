import 'package:flutter_test/flutter_test.dart';
import 'package:covertrack/utils/crew_code.dart';

void main() {
  group('normalizeCrewCode', () {
    test('trims, uppercases and drops spaces and dashes', () {
      expect(normalizeCrewCode('  abcd efgh '), 'ABCDEFGH');
      expect(normalizeCrewCode('ab-cd-23-45'), 'ABCD2345');
      expect(normalizeCrewCode('\tK7M9\nP2QR'), 'K7M9P2QR');
    });

    test('leaves a clean code as it is', () {
      expect(normalizeCrewCode('K7M9P2QR'), 'K7M9P2QR');
    });

    test('empty input gives an empty code', () {
      expect(normalizeCrewCode('   '), '');
    });
  });

  group('looksLikeCrewCode', () {
    test('accepts 8 characters from the alphabet', () {
      expect(looksLikeCrewCode('k7m9 p2qr'), isTrue);
    });

    test('rejects look-alike characters', () {
      expect(looksLikeCrewCode('K7M9P2Q0'), isFalse);
      expect(looksLikeCrewCode('K7M9P2QO'), isFalse);
      expect(looksLikeCrewCode('K7M9P2Q1'), isFalse);
      expect(looksLikeCrewCode('K7M9P2QI'), isFalse);
    });

    test('rejects the wrong length', () {
      expect(looksLikeCrewCode('K7M9P2Q'), isFalse);
      expect(looksLikeCrewCode('K7M9P2QRS'), isFalse);
    });

    test('alphabet has 32 characters and no look-alikes', () {
      expect(crewCodeAlphabet.length, 32);
      for (final bad in ['0', 'O', '1', 'I']) {
        expect(crewCodeAlphabet.contains(bad), isFalse);
      }
    });
  });

  group('crewJoinErrorText', () {
    test('wrong or expired code', () {
      expect(
        crewJoinErrorText(Exception("That code isn't right or has expired.")),
        "That code isn't right or has expired. Ask for a new one.",
      );
    });

    test('admins', () {
      expect(
        crewJoinErrorText(Exception("Company admins can't join a crew.")),
        "Company admins can't join a crew.",
      );
    });

    test('no connection', () {
      expect(
        crewJoinErrorText(Exception('SocketException: failed host lookup')),
        "Couldn't reach CoverTrack. Check your connection and try again.",
      );
    });
  });
}
