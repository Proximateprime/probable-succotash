import 'package:covertrack/utils/calendar_days.dart';
import 'package:flutter_test/flutter_test.dart';

// These pass in any time zone. Run with TZ=America/New_York to check the
// clock change cases (US clocks go forward on 8 March 2026 and back on
// 1 November 2026).
void main() {
  group('CalendarDays.addDays', () {
    test('lands on midnight across the spring clock change', () {
      final due = CalendarDays.addDays(DateTime(2026, 3, 1), 14);
      expect(due, DateTime(2026, 3, 15));
      expect(due.hour, 0);
    });

    test('lands on midnight across the autumn clock change', () {
      final due = CalendarDays.addDays(DateTime(2026, 10, 25), 14);
      expect(due, DateTime(2026, 11, 8));
    });

    test('keeps the time of day and rolls over months and years', () {
      expect(CalendarDays.addDays(DateTime(2026, 12, 25, 9, 30), 10),
          DateTime(2027, 1, 4, 9, 30));
    });

    test('goes back with a negative count', () {
      expect(CalendarDays.addDays(DateTime(2026, 3, 15), -29),
          DateTime(2026, 2, 14));
    });

    test('keeps a UTC time in UTC', () {
      final moved = CalendarDays.addDays(DateTime.utc(2026, 3, 1, 12), 1);
      expect(moved.isUtc, isTrue);
      expect(moved, DateTime.utc(2026, 3, 2, 12));
    });
  });

  group('CalendarDays.between', () {
    test('counts whole days across the spring clock change', () {
      expect(CalendarDays.between(DateTime(2026, 3, 7), DateTime(2026, 3, 9)),
          2);
    });

    test('ignores the time of day', () {
      expect(
          CalendarDays.between(
              DateTime(2026, 5, 1, 23, 59), DateTime(2026, 5, 2, 0, 1)),
          1);
    });

    test('is negative for an earlier day and zero for the same day', () {
      expect(CalendarDays.between(DateTime(2026, 5, 3), DateTime(2026, 5, 1)),
          -2);
      expect(
          CalendarDays.between(
              DateTime(2026, 5, 1, 8), DateTime(2026, 5, 1, 20)),
          0);
    });
  });

  test('startOfDay drops the time', () {
    expect(CalendarDays.startOfDay(DateTime(2026, 5, 1, 17, 45)),
        DateTime(2026, 5, 1));
  });
}
