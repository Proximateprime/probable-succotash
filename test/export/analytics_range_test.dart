import 'package:flutter_test/flutter_test.dart';
import 'package:covertrack/models/analytics_model.dart';

void main() {
  final now = DateTime(2026, 3, 15, 14, 30);

  test('Last 7 Days covers today and the 6 days before it', () {
    expect(DateRange.last7Days.getStartDate(now: now), DateTime(2026, 3, 9));
    expect(
      DateRange.last7Days.getEndDate(now: now),
      DateTime(2026, 3, 15, 23, 59, 59, 999),
    );
  });

  test('Last 30 Days covers today and the 29 days before it', () {
    expect(DateRange.last30Days.getStartDate(now: now), DateTime(2026, 2, 14));
  });

  test('All Time starts far in the past', () {
    expect(
      DateRange.allTime.getStartDate(now: now).isBefore(DateTime(2001)),
      isTrue,
    );
  });
}
