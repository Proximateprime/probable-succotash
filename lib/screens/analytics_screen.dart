import 'dart:io';
import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/analytics_model.dart';
import '../models/session_model.dart';
import '../models/user_model.dart';
import '../services/supabase_service.dart';
import '../utils/calendar_days.dart';
import '../utils/session_stats.dart';
import '../widgets/app_ui.dart';

class AnalyticsScreen extends StatefulWidget {
  const AnalyticsScreen({Key? key}) : super(key: key);

  @override
  State<AnalyticsScreen> createState() => _AnalyticsScreenState();
}

class _AnalyticsScreenState extends State<AnalyticsScreen> {
  /// Above this many days the chart only plots days that had jobs.
  static const int _maxZeroFilledDays = 92;

  UserProfile? _currentUser;
  bool _isLoading = true;
  bool _loadFailed = false;
  // Bumped on every load so an older, slower load can't overwrite a newer
  // date range's numbers.
  int _loadGeneration = 0;
  DateRange _selectedRange = DateRange.last30Days;
  DateTimeRange? _customRange;

  List<TrackingSession> _sessions = [];
  List<WorkerStats> _workerStats = [];
  AnalyticsSummary _summary = AnalyticsSummary.empty();
  DateTime _rangeFrom = SessionStats.rangeStart(29);
  DateTime _rangeTo = DateTime.now();

  @override
  void initState() {
    super.initState();
    _loadAnalytics();
  }

  Future<void> _loadAnalytics() async {
    final generation = ++_loadGeneration;
    bool isStale() => !mounted || generation != _loadGeneration;
    setState(() => _isLoading = true);

    try {
      final supabase = context.read<SupabaseService>();
      final profile = await supabase.fetchCurrentUserProfile();

      if (isStale()) return;
      final userId = supabase.currentUserId;
      if (profile == null || userId == null) {
        setState(() {
          _currentUser = null;
          _sessions = [];
          _workerStats = [];
          _summary = AnalyticsSummary.empty();
          // Signed in but no profile came back: that's a failed load.
          _loadFailed = userId != null;
          _isLoading = false;
        });
        return;
      }

      // Local calendar days. The service sends these to the server as UTC.
      final range = _effectiveRange();
      final dateFrom =
          DateTime(range.start.year, range.start.month, range.start.day);
      final dateTo = DateTime(
          range.end.year, range.end.month, range.end.day, 23, 59, 59, 999);

      if (profile.role == 'corporate_admin') {
        final teamSessions = await supabase.fetchTeamSessions(
          userId,
          dateFrom: dateFrom,
          dateTo: dateTo,
        );
        final workers = await supabase.fetchTeamWorkers(userId);
        final ownSessions = await supabase.fetchUserSessions(
          userId,
          dateFrom: dateFrom,
          dateTo: dateTo,
        );

        // The admin's own jobs count too. A job can come back from both
        // calls, so merge by id.
        final byId = <String, TrackingSession>{};
        for (final sessions in teamSessions.values) {
          for (final session in sessions) {
            byId[session.id] = session;
          }
        }
        for (final session in ownSessions) {
          byId[session.id] = session;
        }
        final mergedSessions = byId.values.toList()
          ..sort((a, b) => a.startTime.compareTo(b.startTime));

        final sessionsByUser = <String, List<TrackingSession>>{};
        for (final session in mergedSessions) {
          sessionsByUser.putIfAbsent(session.userId, () => []).add(session);
        }

        final people = <UserProfile>[
          profile,
          ...workers.where((worker) => worker.id != userId),
        ];
        final workerStats = people
            .map((person) =>
                _buildWorkerStats(person, sessionsByUser[person.id] ?? []))
            .where((stat) => stat.workerId != userId || stat.sessionCount > 0)
            .toList()
          ..sort((a, b) =>
              b.averageCoveragePercent.compareTo(a.averageCoveragePercent));

        if (isStale()) return;
        setState(() {
          _currentUser = profile;
          _loadFailed = false;
          _sessions = mergedSessions;
          _workerStats = workerStats;
          _rangeFrom = dateFrom;
          _rangeTo = dateTo;
          _summary = _buildSummary(
            sessions: mergedSessions,
            dateFrom: dateFrom,
            dateTo: dateTo,
          );
          _isLoading = false;
        });
      } else {
        final sessions = await supabase.fetchUserSessions(
          userId,
          dateFrom: dateFrom,
          dateTo: dateTo,
        );

        if (isStale()) return;
        setState(() {
          _currentUser = profile;
          _loadFailed = false;
          _sessions = List<TrackingSession>.of(sessions)
            ..sort((a, b) => a.startTime.compareTo(b.startTime));
          _workerStats = [];
          _rangeFrom = dateFrom;
          _rangeTo = dateTo;
          _summary = _buildSummary(
            sessions: sessions,
            dateFrom: dateFrom,
            dateTo: dateTo,
          );
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('Analytics load failed: $e');
      if (!mounted || generation != _loadGeneration) return;
      // Don't leave the last range's numbers under the new range's label.
      setState(() {
        _sessions = [];
        _workerStats = [];
        _summary = AnalyticsSummary.empty();
        _loadFailed = true;
        _isLoading = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        AppSnackBar.error(
            "Couldn't load analytics. Pull down to try again."),
      );
    }
  }

  DateTimeRange _effectiveRange() {
    final custom = _customRange;
    if (custom != null) return custom;
    return DateTimeRange(
      start: _selectedRange.getStartDate(),
      end: _selectedRange.getEndDate(),
    );
  }

  Future<void> _pickCustomDateRange() async {
    final currentRange = _effectiveRange();
    final now = DateTime.now();
    final lastDate = DateTime(now.year, now.month, now.day);
    final firstDate = DateTime(2020);
    var initialStart = currentRange.start.isBefore(firstDate)
        ? firstDate
        : currentRange.start;
    if (initialStart.isAfter(lastDate)) initialStart = lastDate;
    var initialEnd =
        DateTime(currentRange.end.year, currentRange.end.month, currentRange.end.day);
    if (initialEnd.isAfter(lastDate)) initialEnd = lastDate;
    if (initialEnd.isBefore(initialStart)) initialEnd = initialStart;

    final picked = await showDateRangePicker(
      context: context,
      firstDate: firstDate,
      lastDate: lastDate,
      initialDateRange: DateTimeRange(start: initialStart, end: initialEnd),
    );

    if (picked == null) return;

    setState(() {
      _customRange = picked;
    });
    await _loadAnalytics();
  }

  String _csvEscape(String value) {
    final sanitized = value.replaceAll('"', '""');
    return '"$sanitized"';
  }

  String _buildCsvContent() {
    final buffer = StringBuffer();
    buffer.writeln(
      'session_id,property_id,user_id,start_time,end_time,coverage_percent,acres_treated,distance_miles,path_points,swath_width_feet,overlap_percent,overlap_savings_estimate,partial_completion_reason',
    );

    for (final session in _sessions) {
      buffer.writeln([
        _csvEscape(session.id),
        _csvEscape(session.propertyId),
        _csvEscape(session.userId),
        _csvEscape(session.startTime.toLocal().toIso8601String()),
        _csvEscape(session.endTime?.toLocal().toIso8601String() ?? ''),
        session.coveragePercent?.toStringAsFixed(2) ?? '',
        SessionStats.acresTreated(session).toStringAsFixed(3),
        SessionStats.distanceMiles(session).toStringAsFixed(3),
        session.paths.length.toString(),
        session.swathWidthFeet?.toStringAsFixed(2) ?? '',
        session.overlapPercent?.toStringAsFixed(2) ?? '',
        session.overlapSavingsEstimate?.toStringAsFixed(2) ?? '',
        _csvEscape(session.partialCompletionReason ?? ''),
      ].join(','));
    }

    return buffer.toString();
  }

  Future<void> _exportCsv() async {
    final csv = _buildCsvContent();
    final fileName =
        'covertrack_analytics_${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}.csv';

    try {
      if (kIsWeb) {
        await Clipboard.setData(ClipboardData(text: csv));
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          AppSnackBar.info('CSV copied to clipboard.'),
        );
        return;
      }

      final savePath = await FilePicker.platform.saveFile(
        dialogTitle: 'Save analytics CSV',
        fileName: fileName,
        type: FileType.custom,
        allowedExtensions: const ['csv'],
      );

      if (savePath == null || savePath.trim().isEmpty) {
        return;
      }

      final file = File(savePath);
      await file.writeAsString(csv, flush: true);

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        AppSnackBar.success('CSV saved.'),
      );
    } catch (_) {
      await Clipboard.setData(ClipboardData(text: csv));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        AppSnackBar.warning("Couldn't save the file. CSV copied to clipboard."),
      );
    }
  }

  AnalyticsSummary _buildSummary({
    required List<TrackingSession> sessions,
    required DateTime dateFrom,
    required DateTime dateTo,
  }) {
    if (sessions.isEmpty) {
      return AnalyticsSummary(
        totalSessions: 0,
        totalTrackedMinutes: 0,
        averageSessionMinutes: 0,
        totalAcresCovered: 0,
        averageCoveragePercent: 0,
        dateFrom: dateFrom,
        dateTo: dateTo,
      );
    }

    double totalMinutes = 0;
    double totalAcres = 0;
    double coverageSum = 0;
    int coverageCount = 0;

    for (final session in sessions) {
      totalMinutes += _sessionMinutes(session);
      totalAcres += SessionStats.acresTreated(session);
      if (session.coveragePercent != null) {
        coverageSum += session.coveragePercent!;
        coverageCount++;
      }
    }

    return AnalyticsSummary(
      totalSessions: sessions.length,
      totalTrackedMinutes: totalMinutes,
      averageSessionMinutes: totalMinutes / sessions.length,
      totalAcresCovered: totalAcres,
      averageCoveragePercent:
          coverageCount == 0 ? 0 : coverageSum / coverageCount,
      dateFrom: dateFrom,
      dateTo: dateTo,
    );
  }

  WorkerStats _buildWorkerStats(
      UserProfile worker, List<TrackingSession> sessions) {
    if (sessions.isEmpty) {
      return WorkerStats.empty(worker.id, worker.email);
    }

    double totalMinutes = 0;
    double totalAcres = 0;
    double coverageSum = 0;
    int coverageCount = 0;

    for (final session in sessions) {
      totalMinutes += _sessionMinutes(session);
      totalAcres += SessionStats.acresTreated(session);
      if (session.coveragePercent != null) {
        coverageSum += session.coveragePercent!;
        coverageCount++;
      }
    }

    return WorkerStats(
      workerId: worker.id,
      workerEmail: worker.email,
      sessionCount: sessions.length,
      totalTrackedMinutes: totalMinutes,
      averageSessionMinutes: totalMinutes / sessions.length,
      totalAcresCovered: totalAcres,
      averageCoveragePercent:
          coverageCount == 0 ? 0 : coverageSum / coverageCount,
    );
  }

  /// Minutes a finished job ran. Unfinished jobs count as 0.
  double _sessionMinutes(TrackingSession session) {
    final duration = SessionStats.duration(session);
    if (duration == null) return 0;
    return duration.inSeconds / 60;
  }

  static DateTime _localDay(DateTime time) {
    final local = time.toLocal();
    return DateTime(local.year, local.month, local.day);
  }

  /// Whole calendar days from [from] to [to], ignoring daylight saving.
  static int _dayOffset(DateTime from, DateTime to) =>
      CalendarDays.between(from, to);

  /// First day shown on the chart. For "All Time" this is the first job.
  DateTime _chartStartDay() {
    final rangeStart = _localDay(_rangeFrom);
    if (_sessions.isEmpty) return rangeStart;
    final firstJobDay = _sessions
        .map((s) => _localDay(s.startTime))
        .reduce((a, b) => a.isBefore(b) ? a : b);
    return firstJobDay.isAfter(rangeStart) && _customRange == null &&
            _selectedRange == DateRange.allTime
        ? firstJobDay
        : rangeStart;
  }

  /// Number of days on the chart's x axis, counting from 0.
  int _chartDaySpan(DateTime startDay) {
    final endDay = _localDay(_rangeTo);
    return math.max(0, _dayOffset(startDay, endDay));
  }

  /// Acres per local day. x is the day's offset from [startDay], so days
  /// with no jobs leave a real gap (or a 0 for short ranges).
  List<FlSpot> _buildAcresSpots(DateTime startDay) {
    final daily = <int, double>{};
    for (final session in _sessions) {
      final offset = _dayOffset(startDay, _localDay(session.startTime));
      if (offset < 0) continue;
      daily.update(offset, (value) => value + SessionStats.acresTreated(session),
          ifAbsent: () => SessionStats.acresTreated(session));
    }
    if (daily.isEmpty) return const [];

    final span = _chartDaySpan(startDay);
    if (span <= _maxZeroFilledDays) {
      return [
        for (var day = 0; day <= span; day++)
          FlSpot(day.toDouble(), daily[day] ?? 0),
      ];
    }

    final offsets = daily.keys.toList()..sort();
    return [
      for (final offset in offsets) FlSpot(offset.toDouble(), daily[offset]!),
    ];
  }

  Widget _buildDateRangePicker() {
    final range = _effectiveRange();
    // Show the start's year too when the range crosses into a new year.
    final startFormat = range.start.year == range.end.year
        ? DateFormat.MMMd()
        : DateFormat.yMMMd();
    final rangeLabel = _customRange == null &&
            _selectedRange == DateRange.allTime
        ? 'Pick dates'
        : '${startFormat.format(range.start)} to ${DateFormat.yMMMd().format(range.end)}';

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DropdownButtonFormField<DateRange>(
            initialValue: _selectedRange,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Date range',
              border: InputBorder.none,
            ),
            items: DateRange.values
                .map(
                  (range) => DropdownMenuItem<DateRange>(
                    value: range,
                    child: Text(range.label),
                  ),
                )
                .toList(),
            onChanged: (value) async {
              if (value == null) return;
              setState(() {
                _selectedRange = value;
                _customRange = null;
              });
              await _loadAnalytics();
            },
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _pickCustomDateRange,
            icon: const Icon(Icons.calendar_today_outlined),
            label: Text(
              rangeLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatCard({
    required String label,
    required String value,
    required IconData icon,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: colorScheme.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: colorScheme.primary),
          ),
          const SizedBox(height: 16),
          // Large numbers shrink to fit instead of overflowing on small
          // phones.
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: colorScheme.primary,
                  fontWeight: FontWeight.w600,
                ),
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryCards() {
    final cards = [
      _buildStatCard(
        label: 'Total acres',
        value: _summary.totalAcresCovered.toStringAsFixed(1),
        icon: Icons.landscape_outlined,
      ),
      _buildStatCard(
        label: 'Average coverage',
        value: '${_summary.averageCoveragePercent.toStringAsFixed(1)}%',
        icon: Icons.track_changes,
      ),
      _buildStatCard(
        label: 'Total time',
        value: _formatMinutes(_summary.totalTrackedMinutes),
        icon: Icons.schedule,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        const spacing = 12.0;
        // Three across on wide screens, otherwise two per row.
        final columns = constraints.maxWidth >= 520 ? 3 : 2;
        final cardWidth =
            (constraints.maxWidth - spacing * (columns - 1)) / columns;
        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: [
            for (final card in cards) SizedBox(width: cardWidth, child: card),
          ],
        );
      },
    );
  }

  String _formatMinutes(double minutes) {
    final duration = Duration(minutes: minutes.round());
    final hours = duration.inHours;
    final mins = duration.inMinutes.remainder(60);
    if (hours == 0) return '${mins}m';
    return '${hours}h ${mins}m';
  }

  Widget _buildLineChart() {
    final startDay = _chartStartDay();
    final span = _chartDaySpan(startDay);
    final spots = _buildAcresSpots(startDay);
    final colorScheme = Theme.of(context).colorScheme;
    final maxAcres =
        spots.isEmpty ? 0.0 : spots.map((s) => s.y).reduce(math.max);
    final labelInterval = math.max(1, (span / 4).ceil()).toDouble();
    final labelFormat = DateFormat.Md();

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Acres over time',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          Text(
            'Acres treated each day in the selected range.',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 18),
          SizedBox(
            height: 240,
            child: spots.isEmpty
                ? _buildEmptyState('No jobs in this date range yet.')
                : LineChart(
                    LineChartData(
                      minX: 0,
                      maxX: math.max(1, span).toDouble(),
                      minY: 0,
                      // Leave room above the top point; avoid a 0 to 0 axis.
                      maxY: maxAcres <= 0 ? 1 : null,
                      gridData: FlGridData(
                        show: true,
                        drawVerticalLine: false,
                        getDrawingHorizontalLine: (_) => FlLine(
                          color:
                              colorScheme.outlineVariant.withValues(alpha: 0.4),
                          strokeWidth: 1,
                        ),
                      ),
                      borderData: FlBorderData(show: false),
                      titlesData: FlTitlesData(
                        topTitles: const AxisTitles(
                            sideTitles: SideTitles(showTitles: false)),
                        rightTitles: const AxisTitles(
                            sideTitles: SideTitles(showTitles: false)),
                        leftTitles: AxisTitles(
                          sideTitles: SideTitles(
                            showTitles: true,
                            reservedSize: 44,
                            getTitlesWidget: (value, meta) => Text(
                              value.toStringAsFixed(1),
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                        ),
                        bottomTitles: AxisTitles(
                          sideTitles: SideTitles(
                            showTitles: true,
                            reservedSize: 32,
                            interval: labelInterval,
                            getTitlesWidget: (value, meta) {
                              if (value < 0 ||
                                  value > span ||
                                  value != value.roundToDouble()) {
                                return const SizedBox.shrink();
                              }
                              final day = DateTime(
                                startDay.year,
                                startDay.month,
                                startDay.day + value.round(),
                              );
                              return Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Text(
                                  labelFormat.format(day),
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                      lineBarsData: [
                        LineChartBarData(
                          spots: spots,
                          // Straight lines: curves can dip below 0 acres.
                          isCurved: false,
                          barWidth: 3,
                          color: colorScheme.primary,
                          belowBarData: BarAreaData(
                            show: true,
                            color: colorScheme.primary.withValues(alpha: 0.16),
                          ),
                          dotData: FlDotData(
                            show: true,
                            checkToShowDot: (spot, _) => spot.y > 0,
                            getDotPainter: (_, __, ___, ____) =>
                                FlDotCirclePainter(
                              radius: 3.5,
                              color: colorScheme.primary,
                              strokeWidth: 0,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildWorkerBarChart() {
    if (_currentUser?.role != 'corporate_admin') {
      return const SizedBox.shrink();
    }
    // A worker with no jobs has no average; a 0% bar would read as bad work.
    final chartStats =
        _workerStats.where((stat) => stat.sessionCount > 0).toList();

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Average coverage by worker',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          Text(
            'Average coverage for each person on your team.',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 18),
          SizedBox(
            height: 240,
            child: chartStats.isEmpty
                ? _buildEmptyState('No team jobs in this date range yet.')
                : BarChart(
                    BarChartData(
                      minY: 0,
                      maxY: 100,
                      gridData: FlGridData(
                        show: true,
                        drawVerticalLine: false,
                        horizontalInterval: 20,
                        getDrawingHorizontalLine: (_) => FlLine(
                          color: Theme.of(context)
                              .colorScheme
                              .outlineVariant
                              .withValues(alpha: 0.4),
                          strokeWidth: 1,
                        ),
                      ),
                      borderData: FlBorderData(show: false),
                      titlesData: FlTitlesData(
                        topTitles: const AxisTitles(
                            sideTitles: SideTitles(showTitles: false)),
                        rightTitles: const AxisTitles(
                            sideTitles: SideTitles(showTitles: false)),
                        leftTitles: AxisTitles(
                          sideTitles: SideTitles(
                            showTitles: true,
                            reservedSize: 34,
                            getTitlesWidget: (value, meta) => Text(
                              '${value.toInt()}%',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                        ),
                        bottomTitles: AxisTitles(
                          sideTitles: SideTitles(
                            showTitles: true,
                            reservedSize: 42,
                            getTitlesWidget: (value, meta) {
                              final index = value.toInt();
                              if (index < 0 || index >= chartStats.length) {
                                return const SizedBox.shrink();
                              }
                              final label = chartStats[index]
                                  .workerEmail
                                  .split('@')
                                  .first;
                              return Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: SizedBox(
                                  width: 64,
                                  child: Text(
                                    label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style:
                                        Theme.of(context).textTheme.bodySmall,
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                      barGroups: List.generate(
                        chartStats.length,
                        (index) => BarChartGroupData(
                          x: index,
                          barRods: [
                            BarChartRodData(
                              toY: chartStats[index]
                                  .averageCoveragePercent
                                  .clamp(0.0, 100.0)
                                  .toDouble(),
                              color: Theme.of(context).colorScheme.primary,
                              width: 20,
                              borderRadius: BorderRadius.circular(6),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildWorkerTable() {
    if (_currentUser?.role != 'corporate_admin') {
      return const SizedBox.shrink();
    }

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Worker breakdown',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 16),
          if (_workerStats.isEmpty)
            _buildEmptyState('No team jobs in this date range yet.')
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                headingRowColor: WidgetStatePropertyAll(
                  Theme.of(context).colorScheme.primary.withValues(alpha: 0.10),
                ),
                columns: const [
                  DataColumn(label: Text('Worker')),
                  DataColumn(label: Text('Jobs')),
                  DataColumn(label: Text('Avg %')),
                  DataColumn(label: Text('Acres')),
                  DataColumn(label: Text('Time')),
                ],
                rows: List.generate(
                  _workerStats.length,
                  (index) {
                    final stat = _workerStats[index];
                    return DataRow(
                      color: WidgetStatePropertyAll(
                        index.isEven
                            ? Theme.of(context)
                                .colorScheme
                                .surfaceContainerLowest
                            : Theme.of(context).colorScheme.surface,
                      ),
                      cells: [
                        DataCell(Text(stat.workerEmail)),
                        DataCell(Text(stat.sessionCount.toString())),
                        DataCell(Text(
                            '${stat.averageCoveragePercent.toStringAsFixed(1)}%')),
                        DataCell(
                            Text(stat.totalAcresCovered.toStringAsFixed(1))),
                        DataCell(
                            Text(_formatMinutes(stat.totalTrackedMinutes))),
                      ],
                    );
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(String message) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 32),
        child: Text(
          message,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyMedium,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Analytics'),
        actions: [
          IconButton(
            tooltip: 'Export CSV',
            onPressed: _sessions.isEmpty ? null : _exportCsv,
            icon: const Icon(Icons.download_outlined),
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _loadAnalytics,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(16),
                children: [
                  _buildDateRangePicker(),
                  const SizedBox(height: 16),
                  if (_loadFailed)
                    AppCard(
                      child: _buildEmptyState(
                          "Couldn't load your jobs for these dates. Pull down to try again."),
                    )
                  else ...[
                    _buildSummaryCards(),
                    const SizedBox(height: 16),
                    _buildLineChart(),
                  ],
                  if (!_loadFailed &&
                      _currentUser?.role == 'corporate_admin') ...[
                    const SizedBox(height: 16),
                    _buildWorkerBarChart(),
                    const SizedBox(height: 16),
                    _buildWorkerTable(),
                  ],
                ],
              ),
            ),
    );
  }
}
