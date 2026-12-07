// Analytics data models for CoverTrack.

import '../utils/session_stats.dart';

/// Totals for the jobs in the selected date range.
class AnalyticsSummary {
  final int totalSessions;
  final double totalTrackedMinutes;
  final double averageSessionMinutes;
  final double totalAcresCovered;
  final double averageCoveragePercent;
  final DateTime dateFrom;
  final DateTime dateTo;

  AnalyticsSummary({
    required this.totalSessions,
    required this.totalTrackedMinutes,
    required this.averageSessionMinutes,
    required this.totalAcresCovered,
    required this.averageCoveragePercent,
    required this.dateFrom,
    required this.dateTo,
  });

  factory AnalyticsSummary.empty() {
    return AnalyticsSummary(
      totalSessions: 0,
      totalTrackedMinutes: 0,
      averageSessionMinutes: 0,
      totalAcresCovered: 0,
      averageCoveragePercent: 0,
      dateFrom: SessionStats.rangeStart(29),
      dateTo: DateTime.now(),
    );
  }
}

class WorkerStats {
  final String workerId;
  final String workerEmail;
  final int sessionCount;
  final double totalTrackedMinutes;
  final double averageSessionMinutes;
  final double totalAcresCovered;
  final double averageCoveragePercent;

  WorkerStats({
    required this.workerId,
    required this.workerEmail,
    required this.sessionCount,
    required this.totalTrackedMinutes,
    required this.averageSessionMinutes,
    required this.totalAcresCovered,
    required this.averageCoveragePercent,
  });

  factory WorkerStats.empty(String workerId, String email) {
    return WorkerStats(
      workerId: workerId,
      workerEmail: email,
      sessionCount: 0,
      totalTrackedMinutes: 0,
      averageSessionMinutes: 0,
      totalAcresCovered: 0,
      averageCoveragePercent: 0,
    );
  }
}

enum DateRange {
  last7Days,
  last30Days,
  allTime,
}

extension DateRangeExt on DateRange {
  String get label {
    switch (this) {
      case DateRange.last7Days:
        return 'Last 7 days';
      case DateRange.last30Days:
        return 'Last 30 days';
      case DateRange.allTime:
        return 'All time';
    }
  }

  /// Start of the first day in the range, local time. "Last 7 days" is
  /// today plus the 6 days before it.
  DateTime getStartDate({DateTime? now}) {
    switch (this) {
      case DateRange.last7Days:
        return SessionStats.rangeStart(6, now: now);
      case DateRange.last30Days:
        return SessionStats.rangeStart(29, now: now);
      case DateRange.allTime:
        return DateTime(2000); // Far past date
    }
  }

  /// Last moment of today, local time.
  DateTime getEndDate({DateTime? now}) {
    final n = now ?? DateTime.now();
    return DateTime(n.year, n.month, n.day, 23, 59, 59, 999);
  }
}
