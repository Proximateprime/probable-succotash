import '../models/session_model.dart';
import 'calendar_days.dart';
import 'coverage_geometry.dart';

/// Shared numbers about a finished job, so the dashboard, analytics and the
/// PDF all agree.
class SessionStats {
  SessionStats._();

  /// Swath width used when a job didn't record one.
  static const double defaultSwathWidthFeet = 15.0;

  static const double _metersPerMile = 1609.344;
  static const double _feetToMeters = 0.3048;
  static const double _sqMetersPerAcre = 4046.8564224;

  /// Distance driven or walked, in miles.
  static double distanceMiles(TrackingSession session) {
    if (session.paths.length < 2) return 0;
    final points = [
      for (final p in session.paths) GeoPoint(p.latitude, p.longitude),
    ];
    final gapStarts = <int>{
      for (var i = 0; i < session.paths.length; i++)
        if (session.paths[i].segmentStart) i,
    };
    // Skips the straight-line hop across a pause or GPS gap, so totals match
    // the live tracking screen.
    return pathDistanceMilesWithGaps(points, gapStarts);
  }

  /// Area treated, in acres: distance times the job's swath width.
  static double acresTreated(
    TrackingSession session, {
    double defaultSwathFeet = defaultSwathWidthFeet,
  }) {
    final swathFeet = (session.swathWidthFeet != null &&
            session.swathWidthFeet! > 0)
        ? session.swathWidthFeet!
        : defaultSwathFeet;
    final meters = distanceMiles(session) * _metersPerMile;
    return meters * swathFeet * _feetToMeters / _sqMetersPerAcre;
  }

  /// How long the job was actively worked, pauses left out, matching the
  /// job summary and the PDF. Jobs saved before active time was stored fall
  /// back to end minus start. Null for a job that was never finished.
  static Duration? duration(TrackingSession session) {
    final end = session.endTime;
    if (end == null) return null;
    final active = session.activeSeconds;
    if (active != null && active >= 0) return Duration(seconds: active);
    final d = end.difference(session.startTime);
    return d.isNegative ? Duration.zero : d;
  }

  /// Start of the day [daysBack] days before today, local time.
  /// `rangeStart(6)` plus today gives 7 calendar days.
  static DateTime rangeStart(int daysBack, {DateTime? now}) {
    final n = now ?? DateTime.now();
    return CalendarDays.addDays(DateTime(n.year, n.month, n.day), -daysBack);
  }
}
