import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:uuid/uuid.dart';

import '../models/exclusion_zone_model.dart';
import '../models/property_model.dart';
import '../utils/map_import_validator.dart';
import '../utils/map_tile_defaults.dart';
import '../widgets/app_ui.dart';
import 'outer_boundary_draw_screen.dart'
    show
        closeRing,
        densifyRing,
        kNeutralMapCenter,
        kNeutralMapZoom,
        kUsgsImageryUrlTemplate,
        lastKnownDeviceLocation,
        polygonProblem;

class ExclusionZoneDrawScreen extends StatefulWidget {
  final Property property;

  /// Saves the full list of zones (it may be empty, which removes them all).
  /// The screen waits for it and only closes once it succeeds.
  final Future<void> Function(List<ExclusionZone>) onZonesSaved;

  const ExclusionZoneDrawScreen({
    Key? key,
    required this.property,
    required this.onZonesSaved,
  }) : super(key: key);

  @override
  State<ExclusionZoneDrawScreen> createState() =>
      _ExclusionZoneDrawScreenState();
}

class _ExclusionZoneDrawScreenState extends State<ExclusionZoneDrawScreen> {
  late MapController _mapController;
  final List<ExclusionZone> _completedZones = [];

  /// Ids of zones drawn on this screen (their edges get filled in on save).
  final Set<String> _newZoneIds = {};

  /// Corners the user tapped for the zone being drawn.
  final List<LatLng> _corners = [];
  bool _isSaving = false;

  /// True once zones are added or removed here and not saved yet.
  bool _hasUnsavedChanges = false;

  /// Property outline(s) used to warn when a zone sits outside it.
  List<List<List<LatLng>>> _boundaryPolygons = const [];

  late LatLng _mapCenter;
  late double _mapZoom;
  bool _hasSeed = false;

  bool get _isDrawing => _corners.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _mapController = MapController();
    _boundaryPolygons = _readBoundaryPolygons();
    _loadExistingZones();
    _initializeMapCenter();
    if (!_hasSeed) _moveToDeviceLocation();
  }

  List<List<List<LatLng>>> _readBoundaryPolygons() {
    final outer = GeoPolygonMath.polygonsFromGeoJson(
      widget.property.outerBoundary,
    );
    if (outer.isNotEmpty) return outer;
    return GeoPolygonMath.polygonsFromGeoJson(widget.property.mapGeojson);
  }

  void _initializeMapCenter() {
    final seedPoints = <LatLng>[];
    for (final polygon in _boundaryPolygons) {
      if (polygon.isNotEmpty) seedPoints.addAll(polygon.first);
    }
    if (seedPoints.isEmpty) {
      for (final zone in _completedZones) {
        seedPoints.addAll(zone.vertices);
      }
    }

    final bounds = _buildBounds(seedPoints);
    if (bounds != null) {
      _mapCenter = LatLng(
        (bounds.north + bounds.south) / 2,
        (bounds.east + bounds.west) / 2,
      );
      _mapZoom = 18;
      _hasSeed = true;
      return;
    }

    _mapCenter = kNeutralMapCenter;
    _mapZoom = kNeutralMapZoom;
  }

  Future<void> _moveToDeviceLocation() async {
    final here = await lastKnownDeviceLocation();
    if (!mounted || here == null || _corners.isNotEmpty) return;
    try {
      _mapController.move(here, 17);
    } catch (_) {
      // Map not ready yet; keep the neutral view.
    }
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

    return LatLngBounds(LatLng(minLat, minLng), LatLng(maxLat, maxLng));
  }

  void _loadExistingZones() {
    final zones = widget.property.exclusionZones;
    if (zones == null) return;
    for (var i = 0; i < zones.length; i++) {
      final existingZone =
          ExclusionZone.tryFromGeoJSON(zones[i], id: 'existing_$i');
      if (existingZone != null) {
        _completedZones.add(existingZone);
      }
    }
  }

  void _showMessage(String message, {Color? color, int seconds = 3}) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: color,
        duration: Duration(seconds: seconds),
      ),
    );
  }

  void _onMapTap(TapPosition tapPosition, LatLng point) {
    if (_isSaving) return;
    if (_corners.isNotEmpty) {
      const distance = Distance(roundResult: false);
      if (distance.as(LengthUnit.Meter, _corners.last, point) < 0.5) return;
    }
    setState(() => _corners.add(point));
  }

  void _undoLastPoint() {
    if (_corners.isEmpty) return;
    setState(() => _corners.removeLast());
  }

  bool _isOutsideBoundary(List<LatLng> corners) {
    if (_boundaryPolygons.isEmpty) return false;
    for (final corner in corners) {
      final inside = _boundaryPolygons
          .any((rings) => GeoPolygonMath.pointInPolygon(corner, rings));
      if (!inside) return true;
    }
    return false;
  }

  Future<void> _finishPolygon() async {
    final problem = polygonProblem(_corners, noun: 'zone');
    if (problem != null) {
      _showMessage(problem, color: Colors.red);
      return;
    }

    final outside = _isOutsideBoundary(_corners);

    final note = await _promptZoneNote();
    if (!mounted) return;

    final zone = ExclusionZone(
      id: const Uuid().v4(),
      vertices: closeRing(_corners),
      createdAt: DateTime.now(),
      notes: note,
      zoneType: 'exclusion_zone',
    );

    setState(() {
      _completedZones.add(zone);
      _newZoneIds.add(zone.id);
      _corners.clear();
      _hasUnsavedChanges = true;
    });

    if (outside) {
      _showMessage(
        'Zone ${_completedZones.length} added, but part of it is outside the property boundary.',
        color: Colors.orange.shade800,
        seconds: 4,
      );
    } else {
      _showMessage(
        'Zone ${_completedZones.length} added. Tap Save when you are done.',
        color: Colors.green.shade700,
        seconds: 2,
      );
    }
  }

  Future<String?> _promptZoneNote() async {
    final controller = TextEditingController();

    final result = await showDialog<String?>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Add a note for this zone?'),
        content: TextField(
          controller: controller,
          maxLines: 3,
          textInputAction: TextInputAction.done,
          decoration: const InputDecoration(
            hintText: 'e.g. Septic field, no spray. Bee hive, keep 50 ft away.',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, null),
            child: const Text('Skip'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Save note'),
          ),
        ],
      ),
    );

    controller.dispose();
    if (result == null || result.trim().isEmpty) return null;
    return result.trim();
  }

  void _removeLastZone() {
    if (_completedZones.isEmpty) return;
    setState(() {
      final removed = _completedZones.removeLast();
      _newZoneIds.remove(removed.id);
      _hasUnsavedChanges = true;
    });
  }

  void _clearAll() {
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Clear all zones?'),
        content: Text(
          'Remove all ${_completedZones.length} zones and the one you are drawing? '
          'Nothing changes on the property until you tap Save.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(dialogContext);
              setState(() {
                _completedZones.clear();
                _newZoneIds.clear();
                _corners.clear();
                _hasUnsavedChanges = true;
              });
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            child: const Text('Clear all'),
          ),
        ],
      ),
    );
  }

  Future<void> _saveZones() async {
    if (_isSaving) return;
    if (_isDrawing) {
      _showMessage(
        'Finish or undo the zone you are drawing first.',
        color: Colors.orange.shade800,
      );
      return;
    }

    setState(() => _isSaving = true);

    final zonesToSave = _completedZones
        .map(
          (zone) => _newZoneIds.contains(zone.id)
              ? ExclusionZone(
                  id: zone.id,
                  vertices: densifyRing(zone.vertices),
                  createdAt: zone.createdAt,
                  notes: zone.notes,
                  zoneType: zone.zoneType,
                  label: zone.label,
                  color: zone.color,
                )
              : zone,
        )
        .toList(growable: false);

    try {
      await widget.onZonesSaved(zonesToSave);
      if (!mounted) return;
      final count = zonesToSave.length;
      _showMessage(
        count == 0
            ? 'All no-spray zones removed.'
            : '$count zone${count == 1 ? '' : 's'} saved.',
        color: Colors.green.shade700,
        seconds: 2,
      );
      setState(() => _hasUnsavedChanges = false);
      Navigator.pop(context, true);
    } catch (e) {
      _showMessage(
        FriendlyError.message(
          e,
          fallback:
              'Could not save the zones. Check your connection and try again.',
        ),
        color: Colors.red,
        seconds: 4,
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final drawing = closeRing(_corners);

    // Back or Cancel with unsaved zones asks first.
    return PopScope<Object?>(
      canPop: !_hasUnsavedChanges && !_isDrawing,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) return;
        unawaited(_confirmDiscardFromBack());
      },
      child: Scaffold(
      appBar: AppBar(
        title: const Text('No-spray zones'),
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Center(
              child: Text(
                '${_completedZones.length} zone${_completedZones.length != 1 ? 's' : ''}',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                FlutterMap(
                  mapController: _mapController,
                  options: MapOptions(
                    initialCenter: _mapCenter,
                    initialZoom: _mapZoom,
                    onTap: _onMapTap,
                  ),
                  children: [
                    TileLayer(
                      urlTemplate: MapTileDefaults.satellite(kUsgsImageryUrlTemplate),
                      userAgentPackageName: MapTileDefaults.userAgent,
                      errorImage: MapTileDefaults.offlineTileImage,
                      evictErrorTileStrategy:
                          EvictErrorTileStrategy.notVisibleRespectMargin,
                    ),
                    if (_boundaryPolygons.isNotEmpty)
                      PolylineLayer(
                        polylines: [
                          for (final polygon in _boundaryPolygons)
                            if (polygon.isNotEmpty)
                              Polyline(
                                points: closeRing(polygon.first),
                                strokeWidth: 2,
                                color: const Color(0xFFFBC02D),
                              ),
                        ],
                      ),
                    if (_completedZones.isNotEmpty)
                      PolygonLayer(
                        polygons: _completedZones
                            .map(
                              (zone) => Polygon(
                                points: zone.vertices,
                                color: Colors.red.withValues(alpha: 0.3),
                                borderStrokeWidth: 2,
                                borderColor: Colors.red,
                                isFilled: true,
                              ),
                            )
                            .toList(),
                      ),
                    if (_corners.length >= 3)
                      PolygonLayer(
                        polygons: [
                          Polygon(
                            points: drawing,
                            color:
                                const Color(0xFF26A69A).withValues(alpha: 0.20),
                            borderStrokeWidth: 2,
                            borderColor: const Color(0xFF00897B),
                            isFilled: true,
                          ),
                        ],
                      )
                    else if (_corners.length == 2)
                      PolylineLayer(
                        polylines: [
                          Polyline(
                            points: _corners,
                            strokeWidth: 2,
                            color: const Color(0xFF00897B),
                          ),
                        ],
                      ),
                    if (_corners.isNotEmpty)
                      MarkerLayer(
                        markers: _corners
                            .map(
                              (corner) => Marker(
                                point: corner,
                                width: 14,
                                height: 14,
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: const Color(0xFF00897B),
                                      width: 2,
                                    ),
                                  ),
                                ),
                              ),
                            )
                            .toList(),
                      ),
                  ],
                ),
                Positioned(
                  left: 12,
                  right: 12,
                  top: 12,
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _isDrawing
                                  ? 'Drawing: ${_corners.length} corner${_corners.length == 1 ? '' : 's'}'
                                  : 'Ready',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _isDrawing
                                  ? 'Tap more corners, then tap the check to finish.'
                                  : 'Tap the map at each corner of a no-spray area.',
                              style: TextStyle(
                                fontSize: 13,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 12,
                  bottom: 16,
                  child: Column(
                    children: [
                      if (_isDrawing) ...[
                        FloatingActionButton(
                          onPressed: _isSaving ? null : _finishPolygon,
                          tooltip: 'Finish zone',
                          heroTag: 'finish',
                          backgroundColor: Colors.green,
                          foregroundColor: Colors.white,
                          child: const Icon(Icons.check),
                        ),
                        const SizedBox(height: 12),
                        FloatingActionButton(
                          onPressed: _isSaving ? null : _undoLastPoint,
                          tooltip: 'Undo last corner',
                          heroTag: 'undo',
                          backgroundColor: Colors.blue,
                          foregroundColor: Colors.white,
                          child: const Icon(Icons.undo),
                        ),
                      ] else if (_completedZones.isNotEmpty)
                        FloatingActionButton(
                          onPressed: _isSaving ? null : _removeLastZone,
                          tooltip: 'Remove last zone',
                          heroTag: 'remove_last_zone',
                          backgroundColor: Colors.deepOrange,
                          foregroundColor: Colors.white,
                          child: const Icon(Icons.delete_outline),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Container(
            color: Colors.grey[900],
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _isSaving
                            ? null
                            : () => Navigator.maybePop(context, false),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: const BorderSide(color: Colors.white54),
                          minimumSize: const Size.fromHeight(52),
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                        ),
                        child: const Text('Cancel'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: (_isSaving ||
                                (_completedZones.isEmpty && !_isDrawing))
                            ? null
                            : _clearAll,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.red,
                          foregroundColor: Colors.white,
                          minimumSize: const Size.fromHeight(52),
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                        ),
                        child: const Text('Clear all'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: _isSaving ? null : _saveZones,
                        icon: _isSaving
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  valueColor:
                                      AlwaysStoppedAnimation<Color>(Colors.white),
                                ),
                              )
                            : const Icon(Icons.save),
                        label: const Text('Save'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.green.shade700,
                          foregroundColor: Colors.white,
                          minimumSize: const Size.fromHeight(52),
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    ),
    );
  }

  Future<void> _confirmDiscardFromBack() async {
    final discard = await confirmDiscardUnsavedChanges(context);
    if (!mounted || !discard) return;
    setState(() {
      _hasUnsavedChanges = false;
      _corners.clear();
    });
    Navigator.pop(context, false);
  }

  @override
  void dispose() {
    _mapController.dispose();
    super.dispose();
  }
}
