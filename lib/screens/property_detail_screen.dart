// ignore_for_file: use_build_context_synchronously

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/property_model.dart';
import '../models/session_model.dart';
import '../models/user_model.dart';
import '../models/exclusion_zone_model.dart';
import '../services/recommended_path_service.dart';
import '../services/supabase_service.dart';
import '../utils/calendar_days.dart';
import '../utils/map_import_validator.dart';
import '../utils/map_tile_defaults.dart';
import '../widgets/app_ui.dart';
import '../widgets/crew_invite_widgets.dart';
import '../widgets/orthomosaic_image.dart';
import 'tracking_screen.dart';
import 'webodm_screen.dart';
import 'plan_selection_screen.dart';
import 'exclusion_zone_draw_screen.dart';
import 'outer_boundary_draw_screen.dart';
import 'walk_boundary_setup.dart';

class PropertyDetailScreen extends StatefulWidget {
  final Property property;

  const PropertyDetailScreen({Key? key, required this.property})
      : super(key: key);

  @override
  State<PropertyDetailScreen> createState() => _PropertyDetailScreenState();
}

class _PropertyDetailScreenState extends State<PropertyDetailScreen> {
  static const String _satelliteUrlTemplate = kUsgsImageryUrlTemplate;
  late Property _property;
  List<TrackingSession> _sessions = [];
  List<UserProfile> _availableWorkers = [];
  UserProfile? _currentUser;
  MapLimitCheckResult? _mapLimit;
  bool _isLoading = false;
  bool _hasLoadedOnce = false;
  bool _isStarting = false;
  bool _isDeleting = false;
  bool _isAssigning = false;
  LatLng? _deviceLocation;
  bool _isGeneratingRecommendedPath = false;
  double _currentSwathWidthFeet = RecommendedPathService.defaultSwathWidthFeet;
  List<Polygon> _exclusionPolygons = [];
  List<_ExclusionNotePin> _exclusionNotePins = [];
  List<Polyline> _outerBoundaryDashed = [];
  List<Polyline> _recommendedPathDashed = [];
  LatLngBounds? _mapBounds;

  /// Geodesic area of the property outline, in acres.
  double? _totalAcres;

  /// [_totalAcres] minus the exclusion zones: what actually gets sprayed.
  double? _sprayableAcres;
  static const List<String> _treatmentTypeOptions = [
    'Preemergent',
    'Postemergent',
    'Fertilizer',
    'Insecticide',
    'Custom',
  ];

  String _selectedTreatmentType = 'Preemergent';
  final TextEditingController _customTreatmentTypeController =
      TextEditingController();
  final TextEditingController _amountUsedController = TextEditingController();
  final TextEditingController _amountWastedController = TextEditingController();
  final TextEditingController _acresCoveredController = TextEditingController();
  final TextEditingController _applicationRateController =
      TextEditingController();
  final TextEditingController _chemicalCostController = TextEditingController();
  final TextEditingController _defaultTankCapacityController =
      TextEditingController();
  String _amountUnit = 'gal';
  int _frequencyDays = 30;
  DateTime _lastApplicationDate = DateTime.now();
  double? _realUsagePerAcre;
  double? _estimatedRemainingAmount;
  bool _isSavingTreatment = false;
  bool _outdoorModeEnabled = false;

  @override
  void initState() {
    super.initState();
    _loadInteractionPrefs();
    _property = widget.property;
    _prepareMapLayers();
    _hydrateTreatmentFormFromProperty();
    _loadData();
    _loadDeviceLocation();
  }

  /// Only the owner can change or delete a property. Workers and other team
  /// members can view it and start tracking.
  bool get _canEdit {
    final uid = SupabaseService().currentUserId;
    return uid != null && uid == _property.ownerId;
  }

  bool get _isCorporateAdmin =>
      (_currentUser?.role ?? '').toLowerCase() == 'corporate_admin';

  Future<void> _loadDeviceLocation() async {
    final here = await lastKnownDeviceLocation();
    if (!mounted || here == null) return;
    setState(() => _deviceLocation = here);
  }

  String _errorText(Object error, String fallback) =>
      FriendlyError.message(error, fallback: fallback);

  @override
  void dispose() {
    _customTreatmentTypeController.dispose();
    _amountUsedController.dispose();
    _amountWastedController.dispose();
    _acresCoveredController.dispose();
    _applicationRateController.dispose();
    _chemicalCostController.dispose();
    _defaultTankCapacityController.dispose();
    super.dispose();
  }

  void _showSnackBar(SnackBar snackBar) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(snackBar);
  }

  Future<void> _loadInteractionPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      setState(() {
        _outdoorModeEnabled = prefs.getBool('tracking_outdoor_mode') ?? false;
      });
    } catch (_) {
      // Non-critical: defaults are fine if prefs fail to load.
    }
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);

    try {
      final supabase = context.read<SupabaseService>();
      final profile = await supabase.fetchCurrentUserProfile();
      final limit = await supabase.checkCurrentUserMapLimit();
      final updatedProperty = await supabase.fetchProperty(_property.id);
      final sessions = await supabase.fetchPropertySessions(_property.id);
      final latestSwathWidth =
          await supabase.fetchLatestPropertySwathWidthFeet(_property.id);

      List<UserProfile> workers = [];
      if ((profile?.role ?? '').toLowerCase() == 'corporate_admin') {
        // Only needed to assign workers; a failure keeps the last list.
        try {
          workers = await supabase.fetchAssignableWorkers();
        } catch (_) {
          workers = _availableWorkers;
        }
      }

      if (!mounted) return;

      setState(() {
        _hasLoadedOnce = true;
        _currentUser = profile;
        _mapLimit = limit;
        _property = updatedProperty ?? _property;
        _sessions = sessions;
        _currentSwathWidthFeet =
            latestSwathWidth ?? RecommendedPathService.defaultSwathWidthFeet;
        _availableWorkers = workers;
        _prepareMapLayers();
        _hydrateTreatmentFormFromProperty();
        _prefillAcresCoveredFromSession();
      });
    } catch (e) {
      if (mounted) {
        _showSnackBar(AppSnackBar.error(_errorText(
            e, 'Could not load this property. Check your connection and try again.')));
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  void _hydrateTreatmentFormFromProperty() {
    final treatmentType = _property.treatmentType?.trim();
    if (treatmentType == null || treatmentType.isEmpty) {
      _selectedTreatmentType = 'Preemergent';
      _customTreatmentTypeController.clear();
    } else if (_treatmentTypeOptions.contains(treatmentType)) {
      _selectedTreatmentType = treatmentType;
      _customTreatmentTypeController.clear();
    } else {
      _selectedTreatmentType = 'Custom';
      _customTreatmentTypeController.text = treatmentType;
    }

    _frequencyDays = _property.frequencyDays ?? 30;
    _lastApplicationDate = _property.lastApplication ?? DateTime.now();
    _amountUnit = _property.applicationRateUnit ?? 'gal';
    _applicationRateController.text =
        _property.applicationRatePerAcre?.toStringAsFixed(2) ?? '';
    _chemicalCostController.text =
        _property.chemicalCostPerUnit?.toStringAsFixed(2) ?? '';
    _defaultTankCapacityController.text =
        _property.defaultTankCapacityGallons?.toStringAsFixed(1) ?? '';
  }

  void _prefillAcresCoveredFromSession() {
    if (_acresCoveredController.text.trim().isNotEmpty) {
      return;
    }

    final estimatedAcres = _estimateAcres();
    if (estimatedAcres == null || estimatedAcres <= 0) {
      return;
    }

    double suggestedAcres = estimatedAcres;
    if (_sessions.isNotEmpty) {
      final latest = _sessions.first;
      final coverage = latest.coveragePercent;
      if (coverage != null && coverage > 0) {
        suggestedAcres = estimatedAcres * (coverage / 100);
      }
    }

    _acresCoveredController.text = suggestedAcres.toStringAsFixed(2);
  }

  double? _parsePositiveNumber(String value) {
    final parsed = double.tryParse(value.trim());
    if (parsed == null || parsed <= 0) return null;
    return parsed;
  }

  void _calculateTreatmentUsage() {
    final used = _parsePositiveNumber(_amountUsedController.text);
    final coveredAcres = _parsePositiveNumber(_acresCoveredController.text);
    final wastedRaw = double.tryParse(_amountWastedController.text.trim());
    final wasted = (wastedRaw == null || wastedRaw < 0) ? 0.0 : wastedRaw;

    if (used == null || coveredAcres == null) {
      _showSnackBar(
        AppSnackBar.warning(
            'Enter Amount Used and Acres Covered to calculate.'),
      );
      return;
    }

    final netUsed = (used - wasted).clamp(0.0, double.infinity);
    final usagePerAcre = netUsed / coveredAcres;
    final totalPropertyAcres = _estimateAcres() ?? coveredAcres;
    final remainingAcres =
        (totalPropertyAcres - coveredAcres).clamp(0.0, double.infinity);
    final remainingNeeded = usagePerAcre * remainingAcres;

    setState(() {
      _realUsagePerAcre = usagePerAcre;
      _estimatedRemainingAmount = remainingNeeded;
    });
  }

  Future<void> _saveTreatmentSchedule() async {
    final resolvedTreatmentType = _selectedTreatmentType == 'Custom'
        ? _customTreatmentTypeController.text.trim()
        : _selectedTreatmentType;

    final applicationRate =
        double.tryParse(_applicationRateController.text.trim());
    final chemicalCost = double.tryParse(_chemicalCostController.text.trim());
    final tankCapacity =
        double.tryParse(_defaultTankCapacityController.text.trim());

    if (resolvedTreatmentType.isEmpty) {
      _showSnackBar(
          AppSnackBar.warning('Enter a treatment type before saving.'));
      return;
    }

    if (_frequencyDays <= 0) {
      _showSnackBar(AppSnackBar.warning('Frequency must be at least 1 day.'));
      return;
    }

    // Calendar days: adding 24 hour days lands a day early after a clock
    // change.
    final nextDue = CalendarDays.addDays(_lastApplicationDate, _frequencyDays);

    if (_isSavingTreatment) return;
    try {
      setState(() => _isSavingTreatment = true);

      final payload = <String, dynamic>{
        'treatment_type': resolvedTreatmentType,
        'last_application':
            DateFormat('yyyy-MM-dd').format(_lastApplicationDate),
        'frequency_days': _frequencyDays,
        'next_due': DateFormat('yyyy-MM-dd').format(nextDue),
        'application_rate_per_acre': applicationRate,
        'application_rate_unit': _amountUnit,
        'chemical_cost_per_unit': chemicalCost,
        'default_tank_capacity_gallons': tankCapacity,
      };

      await context
          .read<SupabaseService>()
          .updateProperty(_property.id, payload);

      if (!mounted) return;
      setState(() {
        _property = _property.copyWith(
          treatmentType: resolvedTreatmentType,
          lastApplication: _lastApplicationDate,
          frequencyDays: _frequencyDays,
          nextDue: nextDue,
          applicationRatePerAcre: applicationRate,
          applicationRateUnit: _amountUnit,
          chemicalCostPerUnit: chemicalCost,
          defaultTankCapacityGallons: tankCapacity,
        );
      });

      _showSnackBar(AppSnackBar.success('Treatment schedule saved.'));
    } catch (e) {
      _showSnackBar(AppSnackBar.error(
          _errorText(e, 'Could not save the treatment schedule.')));
    } finally {
      if (mounted) {
        setState(() => _isSavingTreatment = false);
      }
    }
  }

  Widget _buildTreatmentPlannerCard() {
    final nextDueText = _property.nextDue == null
        ? 'Not scheduled'
        : DateFormat.yMMMd().format(_property.nextDue!);

    return AppCard(
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 8),
        title: Text(
          'Treatment Planner',
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
        ),
        subtitle: Text('Next due: $nextDueText'),
        children: [
          if (_sessions.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                children: [
                  const Icon(Icons.info_outline, size: 16, color: Colors.amber),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Set a schedule now. The countdown starts after your first completed job on this property.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: Colors.amber.shade800,
                          ),
                    ),
                  ),
                ],
              ),
            ),
          DropdownButtonFormField<String>(
            initialValue: _selectedTreatmentType,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Treatment Type'),
            items: _treatmentTypeOptions
                .map(
                  (type) => DropdownMenuItem<String>(
                    value: type,
                    child: Text(type, overflow: TextOverflow.ellipsis),
                  ),
                )
                .toList(),
            onChanged: (value) {
              if (value == null) return;
              setState(() => _selectedTreatmentType = value);
            },
          ),
          if (_selectedTreatmentType == 'Custom') ...[
            const SizedBox(height: 10),
            TextField(
              controller: _customTreatmentTypeController,
              decoration: const InputDecoration(
                labelText: 'Custom Treatment Name',
              ),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _amountUsedController,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'Amount Used ($_amountUnit)',
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 98,
                child: DropdownButtonFormField<String>(
                  initialValue: _amountUnit,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Unit'),
                  items: const [
                    DropdownMenuItem(value: 'gal', child: Text('gal')),
                    DropdownMenuItem(value: 'oz', child: Text('oz')),
                  ],
                  onChanged: (value) {
                    if (value == null) return;
                    setState(() => _amountUnit = value);
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _amountWastedController,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: 'Amount Wasted / Left ($_amountUnit) (optional)',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _acresCoveredController,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Property Acres Covered',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _applicationRateController,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: 'Chemical Rate ($_amountUnit per acre)',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _chemicalCostController,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: 'Chemical Cost per $_amountUnit (optional)',
              prefixText: '\$',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _defaultTankCapacityController,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Default Tank Capacity (gal, optional)',
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _prefillAcresCoveredFromSession,
                  icon: const Icon(Icons.auto_fix_high_outlined),
                  label: const Text('Fill in acres'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: AppPrimaryButton(
                  label: 'Calculate usage',
                  icon: Icons.calculate_outlined,
                  onPressed: _calculateTreatmentUsage,
                  isDense: false,
                ),
              ),
            ],
          ),
          if (_realUsagePerAcre != null &&
              _estimatedRemainingAmount != null) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(context)
                    .colorScheme
                    .primaryContainer
                    .withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                      'Real usage: ${_realUsagePerAcre!.toStringAsFixed(2)} $_amountUnit/acre'),
                  const SizedBox(height: 4),
                  Text(
                    'Estimated remaining needed: ${_estimatedRemainingAmount!.toStringAsFixed(2)} $_amountUnit for full property',
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: _lastApplicationDate,
                      firstDate: DateTime(2000),
                      lastDate: DateTime(2100),
                    );
                    if (picked == null || !mounted) return;
                    setState(() => _lastApplicationDate = picked);
                  },
                  icon: const Icon(Icons.event_outlined),
                  label: Text(
                    'Last: ${DateFormat.yMMMd().format(_lastApplicationDate)}',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 130,
                child: DropdownButtonFormField<int>(
                  initialValue: _frequencyDays,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Every'),
                  items: const [30, 60, 90]
                      .map(
                        (days) => DropdownMenuItem<int>(
                          value: days,
                          child: Text('$days days'),
                        ),
                      )
                      .toList(),
                  onChanged: (value) {
                    if (value == null) return;
                    setState(() => _frequencyDays = value);
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_canEdit)
            SizedBox(
              width: double.infinity,
              child: AppPrimaryButton(
                label: _isSavingTreatment
                    ? 'Saving...'
                    : 'Save Treatment Schedule',
                icon: Icons.save_outlined,
                onPressed: _isSavingTreatment ? null : _saveTreatmentSchedule,
                isLoading: _isSavingTreatment,
                isDense: false,
              ),
            )
          else
            Text(
              'Only the property owner can change the schedule.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
        ],
      ),
    );
  }

  void _prepareMapLayers() {
    final mapPoints = _extractGeoPoints(_property.mapGeojson);
    final outerPoints = _extractPolygonVertices(_property.outerBoundary);
    // Prefer outer boundary for the viewport so the preview is tightly zoomed
    // to the spray zone rather than the full drone-map extent.
    final previewPoints =
        outerPoints.isNotEmpty ? outerPoints : mapPoints;

    _mapBounds = _buildBounds(previewPoints);
    _exclusionPolygons = _buildExclusionPolygons(_property.exclusionZones);
    _exclusionNotePins = _buildExclusionNotePins(_property.exclusionZones);
    _outerBoundaryDashed = _buildDashedBoundary(outerPoints);
    _recommendedPathDashed =
        _buildRecommendedPathPreview(_property.recommendedPath);
    _computeAcreage();
  }

  /// Real polygon area (not the bounding box). Uses the outer boundary when
  /// set, otherwise the imported map's polygons. Exclusion zones are taken
  /// away for the sprayable figure.
  void _computeAcreage() {
    var polygons = GeoPolygonMath.polygonsFromGeoJson(_property.outerBoundary);
    if (polygons.isEmpty) {
      polygons = GeoPolygonMath.polygonsFromGeoJson(_property.mapGeojson);
    }
    if (polygons.isEmpty) {
      _totalAcres = null;
      _sprayableAcres = null;
      return;
    }

    final totalSqM = GeoPolygonMath.polygonsAreaSqMeters(polygons);
    if (totalSqM <= 0) {
      _totalAcres = null;
      _sprayableAcres = null;
      return;
    }

    var excludedSqM = 0.0;
    for (final zone in _property.exclusionZones ?? const <Map<String, dynamic>>[]) {
      final polygon = _extractExclusionPolygonGeoJson(zone);
      if (polygon == null) continue;
      excludedSqM += GeoPolygonMath.polygonsAreaSqMeters(
        GeoPolygonMath.polygonsFromGeoJson(polygon),
      );
    }

    final sprayableSqM =
        (totalSqM - excludedSqM).clamp(0.0, totalSqM).toDouble();
    _totalAcres = totalSqM / GeoPolygonMath.sqMetersPerAcre;
    _sprayableAcres = sprayableSqM / GeoPolygonMath.sqMetersPerAcre;
  }

  Future<void> _openBoundarySetupWizard() async {
    if (!mounted || !_canEdit) return;

    // The chooser refreshes this page through onSaved after a save.
    await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => WalkBoundarySetupScreen(
          property: _property,
          onSaved: _loadData,
        ),
      ),
    );
  }

  Future<void> _startTracking() async {
    if (_isStarting) return;
    try {
      setState(() => _isStarting = true);
      final supabase = context.read<SupabaseService>();
      if (supabase.currentUserId == null) return;

      final sessionConfig = await _showTrackingStartDialog();
      if (!mounted || sessionConfig == null) return;

      final prefs = await SharedPreferences.getInstance();
      final outdoorMode = prefs.getBool('tracking_outdoor_mode') ?? false;

      final sessionId = await supabase.createTrackingSession(
        propertyId: _property.id,
        userId: supabase.currentUserId!,
        tankCapacityGallons: sessionConfig.tankCapacityGallons,
        applicationRatePerAcre: sessionConfig.applicationRatePerAcre,
        applicationRateUnit: sessionConfig.applicationRateUnit,
        chemicalCostPerUnit: sessionConfig.chemicalCostPerUnit,
        overlapThreshold: _currentUser?.overlapThreshold,
      );

      if (mounted) {
        // Reload the property as well as its jobs afterwards: finishing a job
        // moves the treatment schedule on the server, so Next due changes.
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => TrackingScreen(
              propertyId: _property.id,
              sessionId: sessionId,
              propertyName: _property.name,
              tankCapacityGallons: sessionConfig.tankCapacityGallons,
              applicationRatePerAcre: sessionConfig.applicationRatePerAcre,
              applicationRateUnit: sessionConfig.applicationRateUnit,
              chemicalCostPerUnit: sessionConfig.chemicalCostPerUnit,
              overlapThreshold: _currentUser?.overlapThreshold ?? 25,
              outdoorMode: outdoorMode,
            ),
          ),
        ).then((_) => _loadData());
      }
    } catch (e) {
      _showSnackBar(
        AppSnackBar.error(
            _errorText(e, 'Could not start tracking for this property.')),
      );
    } finally {
      if (mounted) setState(() => _isStarting = false);
    }
  }

  Future<_TrackingStartConfig?> _showTrackingStartDialog() async {
    final tankController = TextEditingController(
      text: _property.defaultTankCapacityGallons?.toStringAsFixed(1) ?? '',
    );
    final rateController = TextEditingController(
      text: _property.applicationRatePerAcre?.toStringAsFixed(2) ?? '',
    );
    final costController = TextEditingController(
      text: _property.chemicalCostPerUnit?.toStringAsFixed(2) ?? '',
    );
    var unit = _property.applicationRateUnit ?? 'gal';
    String? templateHint;

    final result = await showDialog<_TrackingStartConfig?>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Job setup'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: tankController,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Tank size (gal, optional)',
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: rateController,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        decoration: const InputDecoration(
                          labelText: 'Product rate per acre',
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    SizedBox(
                      width: 100,
                      child: DropdownButtonFormField<String>(
                        initialValue: unit,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Unit'),
                        items: const [
                          DropdownMenuItem(value: 'gal', child: Text('gal')),
                          DropdownMenuItem(value: 'oz', child: Text('oz')),
                        ],
                        onChanged: (value) {
                          if (value == null) return;
                          setDialogState(() => unit = value);
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: costController,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'Cost per $unit (optional)',
                    prefixText: '\$',
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () async {
                        final saved = await _loadTrackingStartTemplate();
                        if (saved == null) {
                          setDialogState(() {
                            templateHint = 'Nothing saved yet.';
                          });
                          return;
                        }

                        setDialogState(() {
                          tankController.text =
                              saved.tankCapacityGallons?.toStringAsFixed(1) ??
                                  '';
                          rateController.text = saved.applicationRatePerAcre
                                  ?.toStringAsFixed(2) ??
                              '';
                          costController.text =
                              saved.chemicalCostPerUnit?.toStringAsFixed(2) ??
                                  '';
                          unit = saved.applicationRateUnit;
                          templateHint = 'Saved setup loaded.';
                        });
                      },
                      icon: const Icon(Icons.download_outlined),
                      label: const Text('Load saved'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        final config = _TrackingStartConfig(
                          tankCapacityGallons:
                              double.tryParse(tankController.text.trim()),
                          applicationRatePerAcre:
                              double.tryParse(rateController.text.trim()),
                          applicationRateUnit: unit,
                          chemicalCostPerUnit:
                              double.tryParse(costController.text.trim()),
                        );
                        await _saveTrackingStartTemplate(config);
                        setDialogState(() {
                          templateHint = 'Saved for this property.';
                        });
                      },
                      icon: const Icon(Icons.save_outlined),
                      label: const Text('Save for next time'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Builder(
                  builder: (_) {
                    final rate = double.tryParse(rateController.text.trim());
                    final suggestedGallons = _suggestedTankFillGallons(
                      applicationRatePerAcre: rate,
                    );
                    if (suggestedGallons == null) {
                      return const Text(
                        'Enter a rate to see how much to put in the tank.',
                      );
                    }
                    return Text(
                      'Suggested fill: ${suggestedGallons.toStringAsFixed(2)} gal to treat the whole property.',
                    );
                  },
                ),
                if (templateHint != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    templateHint!,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, null),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                Navigator.pop(
                  context,
                  _TrackingStartConfig(
                    tankCapacityGallons:
                        double.tryParse(tankController.text.trim()),
                    applicationRatePerAcre:
                        double.tryParse(rateController.text.trim()),
                    applicationRateUnit: unit,
                    chemicalCostPerUnit:
                        double.tryParse(costController.text.trim()),
                  ),
                );
              },
              child: const Text('Start tracking'),
            ),
          ],
        ),
      ),
    );

    tankController.dispose();
    rateController.dispose();
    costController.dispose();
    return result;
  }

  String _trackingTemplateKey() {
    return 'tracking_start_template_${_property.id}';
  }

  Future<void> _saveTrackingStartTemplate(_TrackingStartConfig config) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _trackingTemplateKey(),
      '${config.tankCapacityGallons ?? ''}|${config.applicationRatePerAcre ?? ''}|${config.applicationRateUnit}|${config.chemicalCostPerUnit ?? ''}',
    );
  }

  Future<_TrackingStartConfig?> _loadTrackingStartTemplate() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_trackingTemplateKey());
    if (raw == null || raw.isEmpty) return null;
    final parts = raw.split('|');
    if (parts.length != 4) return null;

    return _TrackingStartConfig(
      tankCapacityGallons: double.tryParse(parts[0]),
      applicationRatePerAcre: double.tryParse(parts[1]),
      applicationRateUnit: parts[2].trim().isEmpty ? 'gal' : parts[2],
      chemicalCostPerUnit: double.tryParse(parts[3]),
    );
  }

  double? _suggestedTankFillGallons({required double? applicationRatePerAcre}) {
    if (applicationRatePerAcre == null || applicationRatePerAcre <= 0) {
      return null;
    }

    final acres = _estimateAcres();
    if (acres == null || acres <= 0) {
      return null;
    }

    return acres * applicationRatePerAcre;
  }


  Future<void> _showMapLimitUpgradeDialog(MapLimitCheckResult limit) async {
    if (!mounted) return;

    final message = mapLimitReachedMessage(limit.activeCount, limit.maxMaps);

    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Map limit reached'),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => PlanSelectionScreen(onPlanSelected: _loadData),
                ),
              ).then((_) {
                if (mounted) _loadData();
              });
            },
            child: const Text('Upgrade'),
          ),
        ],
      ),
    );
  }
  Future<void> _openWebODMBuilder() async {
    if (_currentUser == null || !_canEdit) return;

    final hasExistingMap = _property.hasMapData();

    if (!hasExistingMap) {
      final supabase = context.read<SupabaseService>();
      final limit = await supabase.checkCurrentUserMapLimit();
      if (!mounted) return;
      if (!limit.allowed) {
        await _showMapLimitUpgradeDialog(limit);
        return;
      }
    }

    if (mounted) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => WebODMScreen(
            propertyId: _property.id,
            propertyName: _property.name,
            userTier: _currentUser!.tier,
            hadExistingMap: hasExistingMap,
            onMapImported: () {
              _loadData();
            },
          ),
        ),
      );
    }
  }

  Future<void> _openExclusionZoneDrawer() async {
    if (!_canEdit) return;
    if (!_property.hasDrawableArea()) {
      _showSnackBar(
        AppSnackBar.warning(
            'Set an outer boundary or import a map first, then draw no-spray zones.'),
      );
      return;
    }

    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ExclusionZoneDrawScreen(
          property: _property,
          onZonesSaved: _saveExclusionZones,
        ),
      ),
    );
    if (!mounted || saved != true) return;
    await _loadData();
  }

  Future<void> _openOuterBoundaryDrawer() async {
    if (!_canEdit) return;
    if (!_property.hasDrawableArea()) {
      _showSnackBar(
        AppSnackBar.warning(
            'Use Quick setup to walk or draw the boundary first.'),
      );
      return;
    }

    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => OuterBoundaryDrawScreen(
          property: _property,
          onBoundarySaved: _saveOuterBoundary,
        ),
      ),
    );
    if (!mounted || saved != true) return;
    await _loadData();
  }

  Future<void> _confirmDeleteProperty() async {
    if (!_canEdit || _isDeleting) return;
    // Deleting a property deletes its jobs on the server too (cascade), so
    // say so plainly and nudge toward saving proof PDFs first.
    final hasCompletedJobs = _sessions.any((s) => s.endTime != null);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this property?'),
        content: Text(
          '${hasCompletedJobs ? 'Save any proof PDFs you need first.\n\n' : ''}'
          'This also deletes every job and proof of coverage recorded on '
          '"${_property.name}", for you and your crew. This can\'t be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            child: const Text('Delete property and jobs'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _isDeleting = true);
    try {
      await context.read<SupabaseService>().deleteProperty(_property.id);
      if (!mounted) return;
      _showSnackBar(AppSnackBar.success('Property deleted.'));
      Navigator.pop(context, true);
    } catch (e) {
      _showSnackBar(AppSnackBar.error(
          _errorText(e, 'Could not delete this property. Please try again.')));
    } finally {
      if (mounted) setState(() => _isDeleting = false);
    }
  }

  Future<void> _showEditPropertyDialog() async {
    if (!_canEdit) return;
    final nameController = TextEditingController(text: _property.name);
    final addressController =
        TextEditingController(text: _property.address ?? '');
    final notesController = TextEditingController(text: _property.notes ?? '');
    var saving = false;
    String? errorText;

    await showDialog(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Edit property'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameController,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(labelText: 'Name'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: addressController,
                  decoration: const InputDecoration(labelText: 'Address'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: notesController,
                  maxLines: 3,
                  decoration: const InputDecoration(labelText: 'Notes'),
                ),
                if (errorText != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    errorText!,
                    style: TextStyle(
                      color: Theme.of(dialogContext).colorScheme.error,
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: saving
                  ? null
                  : () async {
                      final trimmedName = nameController.text.trim();
                      if (trimmedName.isEmpty) {
                        setDialogState(
                            () => errorText = 'Enter a name for the property.');
                        return;
                      }
                      final address = addressController.text.trim();
                      final notes = notesController.text.trim();

                      setDialogState(() {
                        saving = true;
                        errorText = null;
                      });
                      try {
                        await context.read<SupabaseService>().updateProperty(
                          _property.id,
                          {
                            'name': trimmedName,
                            'address': address,
                            'notes': notes.isEmpty ? null : notes,
                          },
                        );

                        if (!mounted) return;
                        setState(() {
                          _property = _property.copyWith(
                            name: trimmedName,
                            address: address,
                            notes: notes.isEmpty ? null : notes,
                          );
                        });
                        if (dialogContext.mounted) {
                          Navigator.pop(dialogContext);
                        }
                        _showSnackBar(AppSnackBar.success('Property updated.'));
                      } catch (e) {
                        if (!dialogContext.mounted) return;
                        setDialogState(() {
                          saving = false;
                          errorText = _errorText(
                              e, 'Could not update this property.');
                        });
                      }
                    },
              child: saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Save'),
            ),
          ],
        ),
      ),
    );

    // The controllers are left for the garbage collector: disposing them here
    // would run while the dialog is still animating closed.
  }

  Future<void> _showAssignWorkersSheet() async {
    if (!_canEdit) return;

    final selectedWorkerIds = List<String>.from(_property.assignedTo);
    final knownWorkers = List<UserProfile>.from(_availableWorkers);
    final emailController = TextEditingController();
    String? workerToAdd;
    String? sheetMessage;
    var sheetMessageIsError = false;
    var saving = false;
    var lookingUp = false;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (sheetContext, setModalState) {
            final adminId = SupabaseService().currentUserId;
            final availableToAdd = knownWorkers
                .where((w) => !selectedWorkerIds.contains(w.id))
                .where((w) => SupabaseService.isOwnCrew(w, adminId))
                .toList();
            if (workerToAdd != null &&
                !availableToAdd.any((w) => w.id == workerToAdd)) {
              workerToAdd = null;
            }

            Future<void> addByEmail() async {
              final email = emailController.text.trim().toLowerCase();
              if (email.isEmpty || !email.contains('@')) {
                setModalState(() {
                  sheetMessage = 'Enter the email address your crew member signed up with.';
                  sheetMessageIsError = true;
                });
                return;
              }
              setModalState(() {
                lookingUp = true;
                sheetMessage = null;
              });
              try {
                final worker = await context
                    .read<SupabaseService>()
                    .findWorkerByEmail(email);
                if (!sheetContext.mounted) return;
                setModalState(() {
                  lookingUp = false;
                  if (worker == null) {
                    sheetMessage =
                        'No one on your crew uses that email yet. Tap Invite a crew member to send them a code.';
                    sheetMessageIsError = true;
                    return;
                  }
                  if (!knownWorkers.any((w) => w.id == worker.id)) {
                    knownWorkers.add(worker);
                  }
                  if (!selectedWorkerIds.contains(worker.id)) {
                    selectedWorkerIds.add(worker.id);
                  }
                  emailController.clear();
                  sheetMessage =
                      'Added ${worker.email}. Tap Save to confirm.';
                  sheetMessageIsError = false;
                });
              } catch (e) {
                if (!sheetContext.mounted) return;
                setModalState(() {
                  lookingUp = false;
                  sheetMessage = _errorText(
                      e, 'Could not look up that email. Please try again.');
                  sheetMessageIsError = true;
                });
              }
            }

            final scheme = Theme.of(sheetContext).colorScheme;

            return Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                8,
                16,
                24 + MediaQuery.of(sheetContext).viewInsets.bottom,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Assign to crew member',
                      style: Theme.of(sheetContext).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 12),
                    if (availableToAdd.isNotEmpty) ...[
                      DropdownButtonFormField<String>(
                        key: ValueKey('worker_pick_${availableToAdd.length}'),
                        initialValue: workerToAdd,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Pick from your team',
                        ),
                        items: availableToAdd
                            .map(
                              (worker) => DropdownMenuItem<String>(
                                value: worker.id,
                                child: Text(
                                  worker.email,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: saving
                            ? null
                            : (value) {
                                setModalState(() => workerToAdd = value);
                              },
                      ),
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size.fromHeight(48),
                          ),
                          onPressed: (workerToAdd == null || saving)
                              ? null
                              : () {
                                  setModalState(() {
                                    selectedWorkerIds.add(workerToAdd!);
                                    workerToAdd = null;
                                  });
                                },
                          icon: const Icon(Icons.person_add_alt_1_outlined),
                          label: const Text('Add crew member'),
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                    Text(
                      'Add by email',
                      style: Theme.of(sheetContext).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 6),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: TextField(
                            controller: emailController,
                            enabled: !saving && !lookingUp,
                            keyboardType: TextInputType.emailAddress,
                            autocorrect: false,
                            textInputAction: TextInputAction.done,
                            onSubmitted: (_) => addByEmail(),
                            decoration: const InputDecoration(
                              hintText: 'name@example.com',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SizedBox(
                          height: 48,
                          child: FilledButton(
                            onPressed:
                                (saving || lookingUp) ? null : addByEmail,
                            child: lookingUp
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2),
                                  )
                                : const Text('Add'),
                          ),
                        ),
                      ],
                    ),
                    if (sheetMessage != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        sheetMessage!,
                        style: TextStyle(
                          color: sheetMessageIsError
                              ? scheme.error
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(48),
                        ),
                        onPressed: saving
                            ? null
                            : () => showCrewInviteSheet(context),
                        icon: const Icon(Icons.group_add_outlined),
                        label: const Text('Invite a crew member'),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Assigned',
                      style: Theme.of(sheetContext).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 6),
                    if (selectedWorkerIds.isEmpty)
                      const Text('No crew members assigned yet.')
                    else
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: selectedWorkerIds.map((workerId) {
                          UserProfile? worker;
                          for (final w in knownWorkers) {
                            if (w.id == workerId) {
                              worker = w;
                              break;
                            }
                          }

                          return InputChip(
                            label: Text(worker?.email ?? 'Crew member'),
                            onDeleted: saving
                                ? null
                                : () {
                                    setModalState(() {
                                      selectedWorkerIds.remove(workerId);
                                    });
                                  },
                          );
                        }).toList(),
                      ),
                    const SizedBox(height: 16),
                    AppPrimaryButton(
                      label: saving ? 'Saving...' : 'Save assignments',
                      isLoading: saving,
                      onPressed: (saving || lookingUp)
                          ? null
                          : () async {
                              setModalState(() {
                                saving = true;
                                sheetMessage = null;
                              });
                              final error = await _saveAssignments(
                                  List<String>.from(selectedWorkerIds));
                              if (!sheetContext.mounted) return;
                              if (error == null) {
                                Navigator.pop(sheetContext);
                                return;
                              }
                              setModalState(() {
                                saving = false;
                                sheetMessage = error;
                                sheetMessageIsError = true;
                              });
                            },
                      isDense: false,
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );

    // emailController is left for the garbage collector for the same reason
    // as in the edit dialog: the sheet may still be animating closed.
  }

  /// Called by the zone drawer. Errors are rethrown so the drawer can stay
  /// open and show the message; local state only changes after a good save.
  Future<void> _saveExclusionZones(List<ExclusionZone> zones) async {
    final supabase = context.read<SupabaseService>();
    final geoJsonZones = zones.map((zone) => zone.toStorageMap()).toList();

    await supabase.updateExclusionZones(
      propertyId: _property.id,
      zones: geoJsonZones,
    );

    if (!mounted) return;
    setState(() {
      // The save also cleared the old spray path.
      _property = _property.copyWith(
        exclusionZones: geoJsonZones,
        recommendedPath: null,
      );
      _prepareMapLayers();
    });
  }

  /// Called by the boundary drawer. Errors are rethrown so the drawer can
  /// stay open and show the message.
  Future<void> _saveOuterBoundary(
    List<LatLng>? boundaryPoints, {
    List<LatLng>? rawCorners,
    double? bufferFeet,
  }) async {
    final supabase = context.read<SupabaseService>();
    final geoJsonBoundary =
        (boundaryPoints == null || boundaryPoints.length < 3)
            ? null
            : buildOuterBoundaryGeoJson(
                boundaryPoints,
                rawCorners: rawCorners,
                bufferFeet: bufferFeet,
              );

    await supabase.updateOuterBoundary(
      propertyId: _property.id,
      outerBoundary: geoJsonBoundary,
    );

    if (!mounted) return;
    final hadPath = _property.recommendedPath != null;
    setState(() {
      // The save also cleared the old spray path.
      _property = _property.copyWith(
        outerBoundary: geoJsonBoundary,
        recommendedPath: null,
      );
      _prepareMapLayers();
    });

    final pathNote = hadPath ? ' Generate a new path when you\'re ready.' : '';
    _showSnackBar(
      AppSnackBar.success(
        geoJsonBoundary == null
            ? 'Outer boundary cleared.$pathNote'
            : 'Outer boundary saved.$pathNote',
      ),
    );
  }

  /// Returns null on success, or a friendly error message.
  Future<String?> _saveAssignments(List<String> assignedTo) async {
    if (_isAssigning) return 'Still saving. Please wait a moment.';
    setState(() => _isAssigning = true);
    try {
      final supabase = context.read<SupabaseService>();
      await supabase.updatePropertyAssignments(
        propertyId: _property.id,
        assignedTo: assignedTo,
      );

      if (!mounted) return null;
      setState(() {
        _property = _property.copyWith(assignedTo: assignedTo);
      });
      _showSnackBar(
        AppSnackBar.success(
          'Assignments saved for ${assignedTo.length} crew member${assignedTo.length == 1 ? '' : 's'}.',
        ),
      );
      return null;
    } catch (e) {
      return _errorText(e, 'Could not save crew assignments.');
    } finally {
      if (mounted) setState(() => _isAssigning = false);
    }
  }

  bool get _canManageRecommendedPath =>
      _canEdit && _property.hasDrawableArea();

  bool get _hasRecommendedPath => _recommendedPathDashed.isNotEmpty;

  Future<void> _generateRecommendedPath() async {
    if (_isGeneratingRecommendedPath) return;
    final boundary = _effectiveBoundaryGeoJson();
    if (boundary == null) {
      if (!mounted) return;
      _showSnackBar(
        AppSnackBar.warning(
          'Set an outer boundary or import a polygon map before generating a path.',
        ),
      );
      return;
    }

    setState(() => _isGeneratingRecommendedPath = true);
    try {
      final service = RecommendedPathService();
      final result = service.generate(
        boundaryGeoJson: boundary,
        exclusionZones: _property.exclusionZones ?? const [],
        swathWidthFeet: _currentSwathWidthFeet,
      );

      final supabase = context.read<SupabaseService>();
      await supabase.updateRecommendedPath(
        propertyId: _property.id,
        recommendedPath: result.geoJson,
      );

      if (!mounted) return;
      setState(() {
        _property = _property.copyWith(recommendedPath: result.geoJson);
        _prepareMapLayers();
      });

      _showSnackBar(
        result.usedFallback
            ? AppSnackBar.info(
                'Path ready. It uses simple back-and-forth rows for this shape.')
            : AppSnackBar.success('Recommended path ready.'),
      );
    } on RecommendedPathException catch (e) {
      if (!mounted) return;
      _showSnackBar(AppSnackBar.error(e.message));
    } catch (e) {
      if (!mounted) return;
      _showSnackBar(AppSnackBar.error(
          _errorText(e, 'Could not make a path. Please try again.')));
    } finally {
      if (mounted) {
        setState(() => _isGeneratingRecommendedPath = false);
      }
    }
  }

  Future<void> _clearRecommendedPath() async {
    if (_isGeneratingRecommendedPath) return;
    setState(() => _isGeneratingRecommendedPath = true);
    try {
      final supabase = context.read<SupabaseService>();
      await supabase.clearRecommendedPath(propertyId: _property.id);

      if (!mounted) return;
      setState(() {
        _property = _property.copyWith(recommendedPath: null);
        _prepareMapLayers();
      });

      _showSnackBar(AppSnackBar.success('Recommended path cleared.'));
    } catch (e) {
      if (!mounted) return;
      _showSnackBar(AppSnackBar.error(
          _errorText(e, 'Could not clear the recommended path.')));
    } finally {
      if (mounted) {
        setState(() => _isGeneratingRecommendedPath = false);
      }
    }
  }

  Map<String, dynamic>? _effectiveBoundaryGeoJson() {
    if (_property.outerBoundary != null) {
      return _property.outerBoundary;
    }
    return _extractPolygonFromAnyGeoJson(_property.mapGeojson);
  }

  Map<String, dynamic>? _extractPolygonFromAnyGeoJson(
      Map<String, dynamic>? rawGeoJson) {
    if (rawGeoJson == null) return null;

    final type = (rawGeoJson['type'] ?? '').toString();
    if (type == 'Polygon' && rawGeoJson['coordinates'] is List) {
      return rawGeoJson;
    }

    if (type == 'Feature' && rawGeoJson['geometry'] is Map) {
      final geometry = Map<String, dynamic>.from(
          rawGeoJson['geometry'] as Map<dynamic, dynamic>);
      if ((geometry['type'] ?? '').toString() == 'Polygon' &&
          geometry['coordinates'] is List) {
        return geometry;
      }
    }

    if (type == 'FeatureCollection' && rawGeoJson['features'] is List) {
      final features = rawGeoJson['features'] as List;
      for (final feature in features) {
        if (feature is Map && feature['geometry'] is Map) {
          final geometry = Map<String, dynamic>.from(
              feature['geometry'] as Map<dynamic, dynamic>);
          if ((geometry['type'] ?? '').toString() == 'Polygon' &&
              geometry['coordinates'] is List) {
            return geometry;
          }
        }
      }
    }

    return null;
  }

  List<Polyline> _buildRecommendedPathPreview(dynamic rawPath) {
    final segments = _extractRecommendedPathSegments(rawPath);
    if (segments.isEmpty) return const [];

    final dashes = <Polyline>[];
    for (final segment in segments) {
      dashes.addAll(_dashPolyline(segment));
    }
    return dashes;
  }

  List<List<LatLng>> _extractRecommendedPathSegments(dynamic rawPath) {
    if (rawPath == null) return const [];

    final segments = <List<LatLng>>[];

    void readLineCoordinates(dynamic coordinates) {
      if (coordinates is! List) return;
      final points = <LatLng>[];
      for (final c in coordinates) {
        if (c is List && c.length >= 2) {
          final a = c[0];
          final b = c[1];
          if (a is num && b is num) {
            // GeoJSON positions are always [longitude, latitude].
            final lng = a.toDouble();
            final lat = b.toDouble();
            if (lat.abs() <= 90 && lng.abs() <= 180) {
              points.add(LatLng(lat, lng));
            }
          }
        }
      }
      if (points.length >= 2) {
        segments.add(points);
      }
    }

    if (rawPath is Map) {
      final map = Map<String, dynamic>.from(rawPath);
      final type = (map['type'] ?? '').toString();

      if (type == 'LineString') {
        readLineCoordinates(map['coordinates']);
      } else if (type == 'MultiLineString' && map['coordinates'] is List) {
        for (final line in map['coordinates'] as List) {
          readLineCoordinates(line);
        }
      } else if (type == 'FeatureCollection' && map['features'] is List) {
        for (final feature in map['features'] as List) {
          if (feature is Map && feature['geometry'] is Map) {
            final geometry = Map<String, dynamic>.from(
                feature['geometry'] as Map<dynamic, dynamic>);
            final geometryType = (geometry['type'] ?? '').toString();
            if (geometryType == 'LineString') {
              readLineCoordinates(geometry['coordinates']);
            } else if (geometryType == 'MultiLineString' &&
                geometry['coordinates'] is List) {
              for (final line in geometry['coordinates'] as List) {
                readLineCoordinates(line);
              }
            }
          }
        }
      }
    } else if (rawPath is List) {
      readLineCoordinates(rawPath);
    }

    return segments;
  }

  List<Polyline> _dashPolyline(List<LatLng> points) {
    if (points.length < 2) return const [];

    const dashMeters = 9.0;
    const gapMeters = 7.0;
    const distance = Distance();
    final output = <Polyline>[];

    for (var i = 0; i < points.length - 1; i++) {
      final start = points[i];
      final end = points[i + 1];
      final totalMeters = distance(start, end);
      if (totalMeters <= 0) continue;

      final dashT = (dashMeters / totalMeters).clamp(0.0, 1.0);
      final stepT = ((dashMeters + gapMeters) / totalMeters).clamp(0.0, 1.0);
      if (stepT <= 0) continue;

      for (double t = 0; t < 1; t += stepT) {
        final t2 = (t + dashT).clamp(0.0, 1.0);
        output.add(
          Polyline(
            points: [_lerpLatLng(start, end, t), _lerpLatLng(start, end, t2)],
            strokeWidth: 3,
            color: const Color(0xFF26A69A),
          ),
        );
      }
    }

    return output;
  }

  LatLng _lerpLatLng(LatLng a, LatLng b, double t) {
    return LatLng(
      a.latitude + ((b.latitude - a.latitude) * t),
      a.longitude + ((b.longitude - a.longitude) * t),
    );
  }

  List<LatLng> _extractGeoPoints(Map<String, dynamic>? geoJson) {
    if (geoJson == null) return [];
    final points = <LatLng>[];

    void collect(dynamic node) {
      if (node is Map<String, dynamic>) {
        if (node.containsKey('coordinates')) {
          collect(node['coordinates']);
        }
        if (node.containsKey('features') && node['features'] is List) {
          for (final feature in node['features'] as List) {
            collect(feature);
          }
        }
        if (node.containsKey('geometry')) {
          collect(node['geometry']);
        }
        return;
      }

      if (node is List) {
        if (node.length >= 2 && node[0] is num && node[1] is num) {
          final lng = (node[0] as num).toDouble();
          final lat = (node[1] as num).toDouble();
          points.add(LatLng(lat, lng));
          return;
        }
        for (final child in node) {
          collect(child);
        }
      }
    }

    collect(geoJson);
    return points;
  }

  LatLngBounds? _buildBounds(List<LatLng> points) {
    if (points.isEmpty) return null;

    var minLat = points.first.latitude;
    var maxLat = points.first.latitude;
    var minLng = points.first.longitude;
    var maxLng = points.first.longitude;

    for (final p in points) {
      if (p.latitude < minLat) minLat = p.latitude;
      if (p.latitude > maxLat) maxLat = p.latitude;
      if (p.longitude < minLng) minLng = p.longitude;
      if (p.longitude > maxLng) maxLng = p.longitude;
    }

    return LatLngBounds(
      LatLng(minLat, minLng),
      LatLng(maxLat, maxLng),
    );
  }

  List<Polygon> _buildExclusionPolygons(List<Map<String, dynamic>>? zones) {
    if (zones == null || zones.isEmpty) return [];

    final polygons = <Polygon>[];
    for (final zone in zones) {
      final polygonGeoJson = _extractExclusionPolygonGeoJson(zone);
      if (polygonGeoJson == null) continue;

      final coordinates = polygonGeoJson['coordinates'];
      if (coordinates is! List ||
          coordinates.isEmpty ||
          coordinates.first is! List) {
        continue;
      }

      final ring = coordinates.first as List;
      final points = <LatLng>[];
      for (final vertex in ring) {
        if (vertex is List && vertex.length >= 2) {
          final lng = (vertex[0] as num).toDouble();
          final lat = (vertex[1] as num).toDouble();
          points.add(LatLng(lat, lng));
        }
      }

      if (points.length >= 3) {
        polygons.add(
          Polygon(
            points: points,
            color: Colors.red.withValues(alpha: 0.2),
            borderColor: Colors.red,
            borderStrokeWidth: 2,
            isFilled: true,
          ),
        );
      }
    }

    return polygons;
  }

  List<_ExclusionNotePin> _buildExclusionNotePins(
      List<Map<String, dynamic>>? zones) {
    if (zones == null || zones.isEmpty) return const [];

    final pins = <_ExclusionNotePin>[];
    for (final zone in zones) {
      final note = zone['note']?.toString().trim();
      if (note == null || note.isEmpty) continue;

      final polygonGeoJson = _extractExclusionPolygonGeoJson(zone);
      if (polygonGeoJson == null) continue;
      final ring = _extractPolygonVertices(polygonGeoJson);
      if (ring.length < 3) continue;

      final centroid = _centroid(ring);
      pins.add(
        _ExclusionNotePin(
          point: centroid,
          note: note,
        ),
      );
    }

    return pins;
  }

  Map<String, dynamic>? _extractExclusionPolygonGeoJson(
      Map<String, dynamic> zone) {
    if (zone['polygon'] is Map) {
      final polygon =
          Map<String, dynamic>.from(zone['polygon'] as Map<dynamic, dynamic>);
      if ((polygon['type'] ?? '').toString() == 'Polygon') {
        return polygon;
      }
    }

    if ((zone['type'] ?? '').toString() == 'Polygon') {
      return zone;
    }

    return null;
  }

  LatLng _centroid(List<LatLng> points) {
    if (points.isEmpty) return const LatLng(0, 0);
    final lat =
        points.map((p) => p.latitude).reduce((a, b) => a + b) / points.length;
    final lng =
        points.map((p) => p.longitude).reduce((a, b) => a + b) / points.length;
    return LatLng(lat, lng);
  }

  List<LatLng> _extractPolygonVertices(Map<String, dynamic>? polygonGeoJson) {
    if (polygonGeoJson == null || polygonGeoJson['type'] != 'Polygon') {
      return [];
    }

    final coordinates = polygonGeoJson['coordinates'];
    if (coordinates is! List ||
        coordinates.isEmpty ||
        coordinates.first is! List) {
      return [];
    }

    final ring = coordinates.first as List;
    final vertices = <LatLng>[];
    for (final vertex in ring) {
      if (vertex is List && vertex.length >= 2) {
        vertices.add(
          LatLng((vertex[1] as num).toDouble(), (vertex[0] as num).toDouble()),
        );
      }
    }
    return vertices;
  }

  /// Draws the whole outer boundary as one closed yellow ring.
  List<Polyline> _buildDashedBoundary(List<LatLng> points) {
    if (points.length < 2) return const [];

    final closed = List<LatLng>.from(points);
    if (closed.first.latitude != closed.last.latitude ||
        closed.first.longitude != closed.last.longitude) {
      closed.add(closed.first);
    }

    return [
      Polyline(
        points: closed,
        strokeWidth: 3,
        color: const Color(0xFFFBC02D),
      ),
    ];
  }

  /// Sprayable acres: the real outline area minus exclusion zones.
  double? _estimateAcres() => _sprayableAcres;

  DateTime? _lastTrackedDate() {
    if (_sessions.isEmpty) return null;
    final latest = _sessions
        .map((s) => s.startTime)
        .reduce((a, b) => a.isAfter(b) ? a : b);
    return latest;
  }

  /// Only shown when the property has a real orthomosaic image.
  Widget _buildHeroImage() {
    final scheme = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: SizedBox(
        height: 200,
        width: double.infinity,
        child: OrthomosaicImage(
          stored: _property.orthomosaicUrl!,
          placeholder: Container(color: scheme.surfaceContainerHighest),
          errorWidget: Container(
            color: scheme.surfaceContainerHighest,
            alignment: Alignment.center,
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.image_not_supported_outlined,
                    color: scheme.onSurfaceVariant),
                const SizedBox(height: 8),
                Text(
                  'The map image could not be loaded.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _statCard({
    required String label,
    required String value,
    String? detail,
  }) {
    return Expanded(
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 6),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (detail != null) ...[
              const SizedBox(height: 2),
              Text(
                detail,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  static const double _mapPanelHeight = 300;

  Widget _buildMapPanel() {
    final scheme = Theme.of(context).colorScheme;

    if (_mapBounds == null) {
      final center = _deviceLocation ?? kNeutralMapCenter;
      final zoom = _deviceLocation == null ? kNeutralMapZoom : 16.0;

      return ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: SizedBox(
          height: _mapPanelHeight,
          child: Stack(
            children: [
              Positioned.fill(
                child: FlutterMap(
                  key: ValueKey(
                      'empty_map_${center.latitude}_${center.longitude}'),
                  options: MapOptions(
                    initialCenter: center,
                    initialZoom: zoom,
                    interactionOptions:
                        const InteractionOptions(flags: InteractiveFlag.none),
                  ),
                  children: [
                    TileLayer(
                      urlTemplate: MapTileDefaults.satellite(_satelliteUrlTemplate),
                      userAgentPackageName: MapTileDefaults.userAgent,
                      errorImage: MapTileDefaults.offlineTileImage,
                      evictErrorTileStrategy:
                          EvictErrorTileStrategy.notVisibleRespectMargin,
                    ),
                  ],
                ),
              ),
              Positioned(
                left: 12,
                right: 12,
                bottom: 12,
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.62),
                    borderRadius: BorderRadius.circular(14),
                    border:
                        Border.all(color: Colors.white.withValues(alpha: 0.22)),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _canEdit ? 'No boundary yet' : 'No map yet',
                        style:
                            Theme.of(context).textTheme.titleMedium?.copyWith(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w800,
                                ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _canEdit
                            ? 'Walk the edge of the lawn or draw it on the map to get started.'
                            : 'The property owner has not set up a map for this property yet.',
                        style: Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.copyWith(color: Colors.white),
                      ),
                      if (_canEdit) ...[
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              minimumSize: const Size.fromHeight(48),
                            ),
                            onPressed: _openBoundarySetupWizard,
                            icon: const Icon(Icons.directions_walk),
                            label: const Text('Quick setup'),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final bounds = _mapBounds!;
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: SizedBox(
        height: _mapPanelHeight,
        child: FlutterMap(
          // A new key refits the camera whenever the outline changes.
          key: ValueKey(
            'map_${bounds.south}_${bounds.west}_${bounds.north}_${bounds.east}',
          ),
          options: MapOptions(
            initialCenter: bounds.center,
            initialZoom: 18,
            initialCameraFit: CameraFit.bounds(
              bounds: bounds,
              padding: const EdgeInsets.all(24),
              maxZoom: 19,
            ),
            // No one-finger drag so the page can still scroll past the map.
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.pinchZoom |
                  InteractiveFlag.pinchMove |
                  InteractiveFlag.doubleTapZoom,
            ),
          ),
          children: [
            TileLayer(
              urlTemplate: MapTileDefaults.satellite(_satelliteUrlTemplate),
              userAgentPackageName: MapTileDefaults.userAgent,
              errorImage: MapTileDefaults.offlineTileImage,
              evictErrorTileStrategy:
                  EvictErrorTileStrategy.notVisibleRespectMargin,
            ),
            // Outer boundary in yellow (matches in-session color).
            if (_outerBoundaryDashed.isNotEmpty)
              PolylineLayer(polylines: _outerBoundaryDashed),
            // Exclusion zones in red.
            if (_exclusionPolygons.isNotEmpty)
              PolygonLayer(polygons: _exclusionPolygons),
            if (_recommendedPathDashed.isNotEmpty)
              PolylineLayer(polylines: _recommendedPathDashed),
            if (_exclusionNotePins.isNotEmpty)
              MarkerLayer(
                markers: _exclusionNotePins
                    .map(
                      (pin) => Marker(
                        point: pin.point,
                        width: 48,
                        height: 48,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            showDialog(
                              context: context,
                              builder: (context) => AlertDialog(
                                title: const Text('Zone note'),
                                content: Text(pin.note),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(context),
                                    child: const Text('Close'),
                                  ),
                                ],
                              ),
                            );
                          },
                          child: Center(
                            child: Container(
                              width: 28,
                              height: 28,
                              decoration: BoxDecoration(
                                color: scheme.error,
                                shape: BoxShape.circle,
                                border:
                                    Border.all(color: Colors.white, width: 1.8),
                              ),
                              child: Icon(
                                Icons.sticky_note_2_outlined,
                                color: scheme.onError,
                                size: 15,
                              ),
                            ),
                          ),
                        ),
                      ),
                    )
                    .toList(),
              ),
          ],
        ),
      ),
    );
  }

  static final ButtonStyle _setupButtonStyle = OutlinedButton.styleFrom(
    minimumSize: const Size.fromHeight(48),
    alignment: Alignment.centerLeft,
    padding: const EdgeInsets.symmetric(horizontal: 16),
  );

  Widget _setupButton({
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          style: _setupButtonStyle,
          onPressed: onPressed,
          icon: Icon(icon),
          label: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }

  /// Owner-only tools for the map. Hidden for everyone else.
  Widget _buildMapSetupSection() {
    final hasArea = _property.hasDrawableArea();
    final canImportNewMap =
        _property.hasMapData() || (_mapLimit?.allowed ?? true);

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Map setup',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (!hasArea) ...[
            const SizedBox(height: 4),
            Text(
              'Start with Quick setup. Zones and paths unlock once the boundary is saved.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ],
          _setupButton(
            icon: Icons.directions_walk,
            label: 'Quick setup',
            onPressed: _openBoundarySetupWizard,
          ),
          if (hasArea) ...[
            _setupButton(
              icon: Icons.polyline_outlined,
              label: _property.hasOuterBoundary()
                  ? 'Edit outer boundary'
                  : 'Set outer boundary',
              onPressed: _openOuterBoundaryDrawer,
            ),
            _setupButton(
              icon: Icons.edit_location_alt_outlined,
              label: 'No-spray zones',
              onPressed: _openExclusionZoneDrawer,
            ),
          ],
          _setupButton(
            icon: Icons.map_outlined,
            label: _property.hasMapData() ? 'Update map' : 'Import map',
            onPressed: (_currentUser == null || !canImportNewMap)
                ? null
                : _openWebODMBuilder,
          ),
          if (_canManageRecommendedPath) ...[
            _setupButton(
              icon: _hasRecommendedPath
                  ? Icons.refresh_outlined
                  : Icons.route_outlined,
              label: _isGeneratingRecommendedPath
                  ? 'Working...'
                  : (_hasRecommendedPath
                      ? 'Remake recommended path'
                      : 'Make recommended path'),
              onPressed: _isGeneratingRecommendedPath
                  ? null
                  : _generateRecommendedPath,
            ),
            if (_hasRecommendedPath)
              _setupButton(
                icon: Icons.layers_clear_outlined,
                label: 'Clear path',
                onPressed: _isGeneratingRecommendedPath
                    ? null
                    : _clearRecommendedPath,
              ),
          ],
          if (_isCorporateAdmin)
            _setupButton(
              icon: Icons.group_outlined,
              label: 'Assign to crew member (${_property.assignedTo.length})',
              onPressed: _isAssigning ? null : _showAssignWorkersSheet,
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sprayableAcres = _estimateAcres();
    final totalAcres = _totalAcres;
    final lastTracked = _lastTrackedDate();
    final showFirstLoadSpinner = _isLoading && !_hasLoadedOnce;
    String? sprayableDetail;
    if (totalAcres != null &&
        sprayableAcres != null &&
        (totalAcres - sprayableAcres) > 0.005) {
      sprayableDetail = '${AppFormat.acres(sprayableAcres)} to spray';
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(_property.name),
        actions: [
          if (_canEdit)
            IconButton(
              onPressed: _showEditPropertyDialog,
              icon: Icon(Icons.edit_outlined,
                  size: _outdoorModeEnabled ? 34 : 24),
              tooltip: 'Edit property',
            ),
          if (_canEdit)
            PopupMenuButton<String>(
              icon: Icon(Icons.more_vert, size: _outdoorModeEnabled ? 34 : 24),
              enabled: !_isDeleting,
              onSelected: (value) {
                if (value == 'delete') _confirmDeleteProperty();
              },
              itemBuilder: (context) => [
                const PopupMenuItem(
                  value: 'delete',
                  child: Row(
                    children: [
                      Icon(Icons.delete_outline, color: Colors.red),
                      SizedBox(width: 8),
                      Text('Delete property',
                          style: TextStyle(color: Colors.red)),
                    ],
                  ),
                ),
              ],
            ),
        ],
      ),
      body: showFirstLoadSpinner
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                if (_isLoading || _isDeleting)
                  const LinearProgressIndicator(minHeight: 2),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                    children: [
                      if (_property.hasOrthomosaic()) ...[
                        _buildHeroImage(),
                        const SizedBox(height: 16),
                      ],
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _statCard(
                            label: 'Acres',
                            value: totalAcres == null
                                ? 'N/A'
                                : AppFormat.acres(totalAcres),
                            detail: sprayableDetail,
                          ),
                          const SizedBox(width: 12),
                          _statCard(
                            label: 'Last tracked',
                            value: lastTracked == null
                                ? 'Never'
                                : DateFormat.yMMMd().format(lastTracked),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      _buildMapPanel(),
                      if (_canEdit) ...[
                        const SizedBox(height: 16),
                        _buildMapSetupSection(),
                      ],
                      const SizedBox(height: 16),
                      _buildTreatmentPlannerCard(),
                    ],
                  ).animate().fadeIn(duration: 260.ms),
                ),
              ],
            ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            border: Border(
              top: BorderSide(color: Theme.of(context).dividerColor),
            ),
          ),
          child: SizedBox(
            width: double.infinity,
            height: _outdoorModeEnabled ? 64 : 52,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF2E7D32),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
              onPressed: (_isStarting || showFirstLoadSpinner)
                  ? null
                  : _startTracking,
              icon: _isStarting
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : Icon(Icons.play_arrow,
                      size: _outdoorModeEnabled ? 32 : 24),
              label: Text(
                'Start tracking',
                style: TextStyle(
                  fontSize: _outdoorModeEnabled ? 22 : 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TrackingStartConfig {
  const _TrackingStartConfig({
    required this.tankCapacityGallons,
    required this.applicationRatePerAcre,
    required this.applicationRateUnit,
    required this.chemicalCostPerUnit,
  });

  final double? tankCapacityGallons;
  final double? applicationRatePerAcre;
  final String applicationRateUnit;
  final double? chemicalCostPerUnit;
}

class _ExclusionNotePin {
  const _ExclusionNotePin({
    required this.point,
    required this.note,
  });

  final LatLng point;
  final String note;
}



















