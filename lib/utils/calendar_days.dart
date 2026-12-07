/// Calendar day maths that stays right across daylight saving changes.
///
/// `Duration(days: n)` is always n × 24 hours, so adding or subtracting it
/// across a clock change lands an hour off midnight, which reads as the
/// wrong day. These helpers count calendar days instead.
class CalendarDays {
  CalendarDays._();

  /// Midnight at the start of [time]'s day (local, or UTC for a UTC time).
  static DateTime startOfDay(DateTime time) => time.isUtc
      ? DateTime.utc(time.year, time.month, time.day)
      : DateTime(time.year, time.month, time.day);

  /// [date] moved by [days] calendar days (negative goes back), keeping its
  /// time of day.
  static DateTime addDays(DateTime date, int days) {
    if (date.isUtc) {
      return DateTime.utc(date.year, date.month, date.day + days, date.hour,
          date.minute, date.second, date.millisecond, date.microsecond);
    }
    return DateTime(date.year, date.month, date.day + days, date.hour,
        date.minute, date.second, date.millisecond, date.microsecond);
  }

  /// Whole calendar days from [from] to [to], ignoring the time of day.
  /// Negative when [to] is the earlier day.
  static int between(DateTime from, DateTime to) {
    return DateTime.utc(to.year, to.month, to.day)
        .difference(DateTime.utc(from.year, from.month, from.day))
        .inDays;
  }
}
