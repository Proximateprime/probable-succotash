import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../models/property_model.dart';
import '../utils/coverage_geometry.dart';
import '../utils/map_import_validator.dart';
import '../utils/map_tile_defaults.dart';
import '../widgets/app_ui.dart';

/// Called when a boundary is saved. [boundaryPoints] is the closed, buffered
/// and densified ring that gets stored (null clears the boundary).
/// [rawCorners] are the corners the user placed, before any buffer, and
/// [bufferFeet] is the outward buffer that was applied to them.
typedef OuterBoundarySavedCallback = Future<void> Function(
  List<LatLng>? boundaryPoints, {
  List<LatLng>? rawCorners,
  double? bufferFeet,
});

/// USGS imagery tiles (public domain, no key needed).
const String kUsgsImageryUrlTemplate =
    'https://basemap.nationalmap.gov/arcgis/rest/services/USGSImageryOnly/MapServer/tile/{z}/{y}/{x}';

/// Neutral view of the continental US, used when we know nothing better.
const LatLng kNeutralMapCenter = LatLng(39.8, -98.6);
const double kNeutralMapZoom = 4;

/// The device's last known location, without asking for permission and
/// without waiting for a fresh GPS fix. Null when unknown or not allowed.
Future<LatLng?> lastKnownDeviceLocation() async {
  try {
    final permission = await Geolocator.checkPermission();
    if (permission != LocationPermission.always &&
        permission != LocationPermission.whileInUse) {
      return null;
    }
    final position = await Geolocator.getLastKnownPosition();
    if (position == null) return null;
    return LatLng(position.latitude, position.longitude);
  } catch (_) {
    return null;
  }
}

bool _samePoint(LatLng a, LatLng b) {
  return (a.latitude - b.latitude).abs() < 1e-8 &&
      (a.longitude - b.longitude).abs() < 1e-8;
}

/// Returns [points] with the first point repeated at the end.
List<LatLng> closeRing(List<LatLng> points) {
  if (points.isEmpty) return const [];
  final closed = List<LatLng>.from(points);
  if (closed.length >= 2 && !_samePoint(closed.first, closed.last)) {
    closed.add(closed.first);
  }
  return closed;
}

/// Adds in-between points every [stepMeters] along each edge of a closed
/// ring, so coverage maths and tracking have evenly spaced vertices.
List<LatLng> densifyRing(List<LatLng> closedRing, {double stepMeters = 5.0}) {
  if (closedRing.length < 2) return List<LatLng>.from(closedRing);
  const distance = Distance(roundResult: false);
  final out = <LatLng>[closedRing.first];
  for (var i = 0; i < closedRing.length - 1; i++) {
    final a = closedRing[i];
    final b = closedRing[i + 1];
    final meters = distance.as(LengthUnit.Meter, a, b);
    final steps = (meters / stepMeters).floor();
    for (var s = 1; s <= steps; s++) {
      final t = s / (steps + 1);
      out.add(LatLng(
        a.latitude + (b.latitude - a.latitude) * t,
        a.longitude + (b.longitude - a.longitude) * t,
      ));
    }
    out.add(b);
  }
  return out;
}

/// Drops points that sit on a straight line between their neighbours, so a
/// ring saved with extra in-between points shows only its real corners.
List<LatLng> simplifyCollinear(List<LatLng> ring, {double toleranceMeters = 0.3}) {
  final open = GeoPolygonMath.openRing(ring);
  if (open.length <= 3) return open;
  const distance = Distance(roundResult: false);
  final kept = <LatLng>[];
  for (var i = 0; i < open.length; i++) {
    final prev = open[(i - 1 + open.length) % open.length];
    final current = open[i];
    final next = open[(i + 1) % open.length];
    final base = distance.as(LengthUnit.Meter, prev, next);
    if (base < 0.01) {
      kept.add(current);
      continue;
    }
    final legA = distance.as(LengthUnit.Meter, prev, current);
    final legB = distance.as(LengthUnit.Meter, current, next);
    // Triangle area via Heron's formula gives the point's offset from the line.
    final s = (legA + legB + base) / 2;
    final areaSq = s * (s - legA) * (s - legB) * (s - base);
    final area = areaSq > 0 ? math.sqrt(areaSq) : 0.0;
    final offset = 2 * area / base;
    if (offset > toleranceMeters) kept.add(current);
  }
  return kept.length >= 3 ? kept : open;
}

/// Friendly reason why [corners] can't be saved as a polygon, or null.
String? polygonProblem(List<LatLng> corners, {String noun = 'boundary'}) {
  final open = GeoPolygonMath.openRing(corners);
  if (open.length < 3) {
    return 'Tap at least 3 corners to make a $noun.';
  }
  if (GeoPolygonMath.ringAreaSqMeters(open) <= 1.0) {
    return 'That $noun is too small. Tap corners farther apart.';
  }
  if (GeoPolygonMath.isSelfIntersecting(open)) {
    return "The $noun's edges cross each other. Undo a corner or drag the corners so the lines don't cross.";
  }
  return null;
}

/// Builds the stored outer boundary GeoJSON. The corners and the buffer go
/// in `properties`, so editing later starts from the corners the user placed
/// and the buffer is never applied twice.
Map<String, dynamic> buildOuterBoundaryGeoJson(
  List<LatLng> ring, {
  List<LatLng>? rawCorners,
  double? bufferFeet,
}) {
  final closed = closeRing(ring);
  final rawClosed = rawCorners == null ? null : closeRing(rawCorners);
  return {
    'type': 'Polygon',
    'coordinates': [
      closed.map((p) => [p.longitude, p.latitude]).toList(growable: false),
    ],
    'properties': {
      'buffer_feet': bufferFeet ?? 0,
      if (rawClosed != null && rawClosed.length >= 4)
        'raw_coordinates': [
          rawClosed
              .map((p) => [p.longitude, p.latitude])
              .toList(growable: false),
        ],
    },
  };
}

List<LatLng> _readRing(dynamic coordinates) {
  if (coordinates is! List || coordinates.isEmpty || coordinates.first is! List) {
    return [];
  }
  final ring = coordinates.first as List;
  final vertices = <LatLng>[];
  for (final vertex in ring) {
    if (vertex is List &&
        vertex.length >= 2 &&
        vertex[0] is num &&
        vertex[1] is num) {
      vertices.add(
        LatLng((vertex[1] as num).toDouble(), (vertex[0] as num).toDouble()),
      );
    }
  }
  return vertices;
}

List<LatLng> _extractPolygonVertices(Map<String, dynamic>? polygonGeoJson) {
  if (polygonGeoJson == null || polygonGeoJson['type'] != 'Polygon') {
    return [];
  }
  return _readRing(polygonGeoJson['coordinates']);
}

/// Corners stored with a boundary saved by this screen, before the buffer.
List<LatLng> _extractRawCorners(Map<String, dynamic>? polygonGeoJson) {
  final props = polygonGeoJson?['properties'];
  if (props is! Map) return [];
  return _readRing(props['raw_coordinates']);
}

List<LatLng> _extractGeoPoints(Map<String, dynamic>? geoJson) {
  if (geoJson == null) return [];
  final points = <LatLng>[];

  void collect(dynamic node) {
    if (node is Map) {
      if (node.containsKey('coordinates')) collect(node['coordinates']);
      if (node['features'] is List) {
        for (final feature in node['features'] as List) {
          collect(feature);
        }
      }
      if (node.containsKey('geometry')) collect(node['geometry']);
      return;
    }

    if (node is List) {
      if (node.length >= 2 && node[0] is num && node[1] is num) {
        points.add(
            LatLng((node[1] as num).toDouble(), (node[0] as num).toDouble()));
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

LatLng? _centerOf(List<LatLng> points) {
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
  return LatLng((minLat + maxLat) / 2, (minLng + maxLng) / 2);
}

List<LatLng> _applyBuffer(List<LatLng> closedRing, double bufferMeters) {
  if (closedRing.isEmpty || bufferMeters <= 0) return closedRing;
  final expanded = expandRingOutwardMeters(
    [for (final point in closedRing) GeoPoint(point.latitude, point.longitude)],
    bufferMeters,
    closingToleranceDegrees: 1e-10,
  );
  return [
    for (final point in expanded) LatLng(point.latitude, point.longitude),
  ];
}

/// Bottom bar shared by the boundary screens: buffer slider plus two
/// buttons, kept clear of the system navigation bar.
class _BoundaryBottomBar extends StatelessWidget {
  const _BoundaryBottomBar({
    required this.bufferFeet,
    required this.onBufferChanged,
    required this.bufferNote,
    required this.secondaryLabel,
    required this.onSecondary,
    required this.primaryLabel,
    required this.onPrimary,
    required this.isSaving,
    required this.primaryColor,
  });

  final double bufferFeet;
  final ValueChanged<double>? onBufferChanged;
  final String? bufferNote;
  final String secondaryLabel;
  final VoidCallback? onSecondary;
  final String primaryLabel;
  final VoidCallback? onPrimary;
  final bool isSaving;
  final Color primaryColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.grey[900],
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.expand_outlined,
                      color: Colors.white70, size: 18),
                  const SizedBox(width: 8),
                  Text(
                    'Buffer: ${bufferFeet.toStringAsFixed(0)} ft',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                  Expanded(
                    child: Slider(
                      value: bufferFeet.clamp(0, 20).toDouble(),
                      min: 0,
                      max: 20,
                      divisions: 20,
                      label: '${bufferFeet.toStringAsFixed(0)} ft',
                      onChanged: onBufferChanged,
                    ),
                  ),
                ],
              ),
              if (bufferNote != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    bufferNote!,
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: onSecondary,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Colors.white54),
                        minimumSize: const Size.fromHeight(52),
                      ),
                      child: Text(secondaryLabel),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: onPrimary,
                      icon: isSaving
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
                      label: Text(primaryLabel),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: primaryColor,
                        foregroundColor: Colors.white,
                        minimumSize: const Size.fromHeight(52),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class OuterBoundaryDrawScreen extends StatefulWidget {
  const OuterBoundaryDrawScreen({
    Key? key,
    required this.property,
    required this.onBoundarySaved,
  }) : super(key: key);

  final Property property;
  final OuterBoundarySavedCallback onBoundarySaved;

  @override
  State<OuterBoundaryDrawScreen> createState() =>
      _OuterBoundaryDrawScreenState();
}

class _OuterBoundaryDrawScreenState extends State<OuterBoundaryDrawScreen> {
  late final MapController _mapController;

  /// Corners the user tapped (open ring, no repeated closing point).
  /// Edge points are only added when saving, so Undo removes a real corner.
  final List<LatLng> _corners = [];
  bool _editMode = false;
  int? _draggingIdx;
  bool _isSaving = false;
  double _bufferFeet = 0.0;
  // True once corners or the buffer change here and are not saved yet.
  bool _hasUnsavedChanges = false;

  /// Set when an older saved boundary already had a buffer baked in and we
  /// can't recover the corners from before it.
  double? _legacyBufferFeet;

  late LatLng _mapCenter;
  late double _mapZoom;
  bool _hasSeed = false;

  @override
  void initState() {
    super.initState();
    _mapController = MapController();
    _loadExistingBoundary();
    _initializeMapCenter();
    if (!_hasSeed) _moveToDeviceLocation();
  }

  void _initializeMapCenter() {
    final seed = _corners.isNotEmpty
        ? _corners
        : _extractGeoPoints(widget.property.mapGeojson);
    final center = _centerOf(seed);
    if (center != null) {
      _mapCenter = center;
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

  void _loadExistingBoundary() {
    final boundary = widget.property.outerBoundary;
    final storedBuffer = widget.property.resolvedOuterBoundaryBufferFeet;
    final raw = _extractRawCorners(boundary);
    if (raw.length >= 4) {
      _corners
        ..clear()
        ..addAll(GeoPolygonMath.openRing(raw));
      _bufferFeet = storedBuffer.clamp(0, 20).toDouble();
      return;
    }

    final current = _extractPolygonVertices(boundary);
    if (current.isNotEmpty) {
      _corners
        ..clear()
        ..addAll(simplifyCollinear(current));
      // The saved ring already includes any buffer; start at 0 so it is not
      // added a second time.
      _bufferFeet = 0;
      if (storedBuffer > 0) _legacyBufferFeet = storedBuffer;
    }
  }

  void _onMapTap(TapPosition tapPosition, LatLng point) {
    if (_editMode) return;
    if (_corners.isNotEmpty) {
      final last = _corners.last;
      const distance = Distance(roundResult: false);
      if (distance.as(LengthUnit.Meter, last, point) < 0.5) return;
    }
    setState(() {
      _corners.add(point);
      _hasUnsavedChanges = true;
    });
  }

  void _undoLastPoint() {
    if (_corners.isEmpty) return;
    setState(() {
      _corners.removeLast();
      _hasUnsavedChanges = true;
      _draggingIdx = null;
      if (_corners.length < 3) _editMode = false;
    });
  }

  void _clearBoundary() {
    setState(() {
      _corners.clear();
      _editMode = false;
      _draggingIdx = null;
      _legacyBufferFeet = null;
      _hasUnsavedChanges = true;
    });
  }

  void _updateDrag(Offset localPosition) {
    final idx = _draggingIdx;
    if (!_editMode || idx == null || idx >= _corners.length) return;
    final latLng = _mapController.camera
        .pointToLatLng(math.Point(localPosition.dx, localPosition.dy));
    setState(() {
      _corners[idx] = latLng;
      _hasUnsavedChanges = true;
    });
  }

  void _showMessage(String message, {Color color = Colors.red}) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(content: Text(message), backgroundColor: color),
    );
  }

  Future<void> _saveBoundary() async {
    if (_isSaving) return;
    final problem = polygonProblem(_corners);
    if (problem != null) {
      _showMessage(problem);
      return;
    }

    setState(() => _isSaving = true);

    try {
      final rawClosed = closeRing(_corners);
      var ring = rawClosed;
      if (_bufferFeet > 0) {
        ring = _applyBuffer(rawClosed, _bufferFeet * 0.3048);
      }
      ring = densifyRing(ring);

      await widget.onBoundarySaved(
        ring,
        rawCorners: rawClosed,
        bufferFeet: _bufferFeet,
      );

      if (!mounted) return;
      setState(() => _hasUnsavedChanges = false);
      Navigator.pop(context, true);
    } catch (e) {
      _showMessage(FriendlyError.message(
        e,
        fallback: 'Could not save the outer boundary. Please try again.',
      ));
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  void dispose() {
    _mapController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final closedBoundary = closeRing(_corners);
    final scheme = Theme.of(context).colorScheme;

    // Back or Cancel with unsaved corners asks first.
    return PopScope<Object?>(
      canPop: !_hasUnsavedChanges,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) return;
        unawaited(_confirmDiscardFromBack());
      },
      child: Scaffold(
      appBar: AppBar(
        title: const Text('Set Outer Boundary'),
      ),
      body: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                Listener(
                  onPointerMove: (event) => _updateDrag(event.localPosition),
                  onPointerUp: (_) {
                    if (_draggingIdx != null) {
                      setState(() => _draggingIdx = null);
                    }
                  },
                  onPointerCancel: (_) {
                    if (_draggingIdx != null) {
                      setState(() => _draggingIdx = null);
                    }
                  },
                  child: FlutterMap(
                    mapController: _mapController,
                    options: MapOptions(
                      initialCenter: _mapCenter,
                      initialZoom: _mapZoom,
                      onTap: _onMapTap,
                      interactionOptions: InteractionOptions(
                        flags: _editMode
                            ? (InteractiveFlag.all &
                                ~InteractiveFlag.drag &
                                ~InteractiveFlag.flingAnimation)
                            : InteractiveFlag.all,
                      ),
                    ),
                    children: [
                      TileLayer(
                        urlTemplate: MapTileDefaults.satellite(kUsgsImageryUrlTemplate),
                        userAgentPackageName: MapTileDefaults.userAgent,
                        errorImage: MapTileDefaults.offlineTileImage,
                        evictErrorTileStrategy:
                            EvictErrorTileStrategy.notVisibleRespectMargin,
                      ),
                      if (closedBoundary.length >= 4)
                        PolygonLayer(
                          polygons: [
                            Polygon(
                              points: closedBoundary,
                              color: const Color(0xFF2E7D32)
                                  .withValues(alpha: 0.16),
                              borderColor: _editMode
                                  ? Colors.amber
                                  : const Color(0xFF2E7D32),
                              borderStrokeWidth: _editMode ? 3 : 2,
                              isFilled: true,
                            ),
                          ],
                        )
                      else if (_corners.length >= 2)
                        PolylineLayer(
                          polylines: [
                            Polyline(
                              points: _corners,
                              strokeWidth: 3,
                              color: const Color(0xFF2E7D32),
                            ),
                          ],
                        ),
                      if (_corners.isNotEmpty)
                        MarkerLayer(
                          markers: _corners.asMap().entries.map((entry) {
                            final idx = entry.key;
                            final size = _editMode ? 44.0 : 16.0;
                            return Marker(
                              point: entry.value,
                              width: size,
                              height: size,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onPanStart: _editMode
                                    ? (_) => setState(() => _draggingIdx = idx)
                                    : null,
                                onPanEnd: _editMode
                                    ? (_) => setState(() => _draggingIdx = null)
                                    : null,
                                child: Center(
                                  child: Container(
                                    width: _editMode ? 26 : 14,
                                    height: _editMode ? 26 : 14,
                                    decoration: BoxDecoration(
                                      color: _editMode
                                          ? Colors.amber
                                          : Colors.white,
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: _editMode
                                            ? Colors.white
                                            : const Color(0xFF2E7D32),
                                        width: _editMode ? 3 : 2,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                    ],
                  ),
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
                              'Corners: ${_corners.length}',
                              style: const TextStyle(fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _editMode
                                  ? 'Drag a corner to move it. Tap Done to move the map again.'
                                  : 'Tap each corner of the area you spray.',
                              style: TextStyle(
                                fontSize: 13,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            if (_corners.length >= 3) ...[
                              const SizedBox(height: 8),
                              ElevatedButton.icon(
                                icon: Icon(_editMode ? Icons.check : Icons.open_with),
                                label: Text(_editMode ? 'Done' : 'Adjust corners'),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor:
                                      _editMode ? Colors.green : Colors.blue,
                                  foregroundColor: Colors.white,
                                  minimumSize: const Size(140, 48),
                                ),
                                onPressed: () {
                                  setState(() {
                                    _editMode = !_editMode;
                                    _draggingIdx = null;
                                  });
                                },
                              ),
                            ],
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
                      FloatingActionButton(
                        onPressed: _corners.isEmpty ? null : _undoLastPoint,
                        tooltip: 'Undo last corner',
                        heroTag: 'boundary_undo',
                        backgroundColor: Colors.blue,
                        foregroundColor: Colors.white,
                        child: const Icon(Icons.undo),
                      ),
                      const SizedBox(height: 12),
                      FloatingActionButton(
                        onPressed: _corners.isEmpty ? null : _clearBoundary,
                        tooltip: 'Clear boundary',
                        heroTag: 'boundary_clear',
                        backgroundColor: Colors.red,
                        foregroundColor: Colors.white,
                        child: const Icon(Icons.clear),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          _BoundaryBottomBar(
            bufferFeet: _bufferFeet,
            onBufferChanged: _isSaving
                ? null
                : (v) => setState(() {
                      _bufferFeet = v;
                      _hasUnsavedChanges = true;
                    }),
            bufferNote: _legacyBufferFeet == null
                ? null
                : 'Buffer already applied: ${_legacyBufferFeet!.toStringAsFixed(0)} ft. Anything you add here goes on top.',
            secondaryLabel: 'Cancel',
            onSecondary:
                _isSaving ? null : () => Navigator.maybePop(context, false),
            primaryLabel: 'Save',
            onPrimary: _isSaving ? null : _saveBoundary,
            isSaving: _isSaving,
            primaryColor: const Color(0xFF2E7D32),
          ),
        ],
      ),
    ),
    );
  }

  Future<void> _confirmDiscardFromBack() async {
    final discard = await confirmDiscardUnsavedChanges(context);
    if (!mounted || !discard) return;
    setState(() => _hasUnsavedChanges = false);
    Navigator.pop(context, false);
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// BoxBoundaryDrawScreen: tap two diagonal corners to make a rectangle
// ═══════════════════════════════════════════════════════════════════════════════

class BoxBoundaryDrawScreen extends StatefulWidget {
  const BoxBoundaryDrawScreen({
    Key? key,
    required this.property,
    required this.onBoundarySaved,
  }) : super(key: key);

  final Property property;
  final OuterBoundarySavedCallback onBoundarySaved;

  @override
  State<BoxBoundaryDrawScreen> createState() => _BoxBoundaryDrawScreenState();
}

class _BoxBoundaryDrawScreenState extends State<BoxBoundaryDrawScreen> {
  late final MapController _mapController;

  final List<LatLng> _corners = []; // 0, 1, or 2 points
  bool _isSaving = false;
  double _bufferFeet = 0.0;
  // True once corners or the buffer change here and are not saved yet.
  bool _hasUnsavedChanges = false;
  bool _editMode = false;
  int? _draggingCornerIdx;

  late LatLng _mapCenter;
  late double _mapZoom;
  bool _hasSeed = false;

  @override
  void initState() {
    super.initState();
    _mapController = MapController();
    _bufferFeet =
        widget.property.resolvedOuterBoundaryBufferFeet.clamp(0, 20).toDouble();
    _initializeMapCenter();
    if (!_hasSeed) _moveToDeviceLocation();
  }

  void _initializeMapCenter() {
    final outer = _extractPolygonVertices(widget.property.outerBoundary);
    final seed =
        outer.isNotEmpty ? outer : _extractGeoPoints(widget.property.mapGeojson);
    final center = _centerOf(seed);
    if (center != null) {
      _mapCenter = center;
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

  void _showMessage(String message, {Color? color}) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(content: Text(message), backgroundColor: color),
    );
  }

  void _onMapTap(TapPosition _, LatLng point) {
    if (_editMode) return;
    if (_corners.length >= 2) {
      // Don't silently throw away a finished rectangle.
      _showMessage(
        'Your rectangle is set. Tap Clear to start over, or Adjust corners to move one.',
      );
      return;
    }
    setState(() {
      _corners.add(point);
      _hasUnsavedChanges = true;
    });
  }

  void _clearCorners() {
    setState(() {
      _corners.clear();
      _editMode = false;
      _draggingCornerIdx = null;
      _hasUnsavedChanges = true;
    });
  }

  /// Returns a closed 5-point ring for the axis-aligned rectangle.
  List<LatLng> _rectangleRing() {
    if (_corners.length < 2) return const [];
    final p1 = _corners[0];
    final p2 = _corners[1];
    final minLat = math.min(p1.latitude, p2.latitude);
    final maxLat = math.max(p1.latitude, p2.latitude);
    final minLng = math.min(p1.longitude, p2.longitude);
    final maxLng = math.max(p1.longitude, p2.longitude);
    final sw = LatLng(minLat, minLng);
    return [
      sw,
      LatLng(maxLat, minLng),
      LatLng(maxLat, maxLng),
      LatLng(minLat, maxLng),
      sw, // close ring
    ];
  }

  void _updateDrag(Offset localPosition) {
    final idx = _draggingCornerIdx;
    if (!_editMode || idx == null || idx >= _corners.length) return;
    final latLng = _mapController.camera
        .pointToLatLng(math.Point(localPosition.dx, localPosition.dy));
    setState(() {
      _corners[idx] = latLng;
      _hasUnsavedChanges = true;
    });
  }

  Future<void> _saveBoundary() async {
    if (_corners.length < 2 || _isSaving) return;
    final raw = _rectangleRing();
    final problem = polygonProblem(raw, noun: 'rectangle');
    if (problem != null) {
      _showMessage(problem, color: Colors.red);
      return;
    }

    setState(() => _isSaving = true);
    try {
      var ring = raw;
      if (_bufferFeet > 0) ring = _applyBuffer(raw, _bufferFeet * 0.3048);
      await widget.onBoundarySaved(
        densifyRing(ring),
        rawCorners: raw,
        bufferFeet: _bufferFeet,
      );
      if (!mounted) return;
      setState(() => _hasUnsavedChanges = false);
      Navigator.pop(context, true);
    } catch (e) {
      _showMessage(
        FriendlyError.message(
          e,
          fallback: 'Could not save the boundary. Please try again.',
        ),
        color: Colors.red,
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  void dispose() {
    _mapController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rect = _rectangleRing();
    final scheme = Theme.of(context).colorScheme;
    final String instruction = _editMode
        ? 'Drag a corner to move it'
        : _corners.isEmpty
            ? 'Tap corner 1 (any corner)'
            : _corners.length == 1
                ? 'Tap corner 2 (the opposite corner)'
                : 'Rectangle ready. Save it or adjust the corners.';

    // Back with unsaved corners asks first.
    return PopScope<Object?>(
      canPop: !_hasUnsavedChanges,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) return;
        unawaited(_confirmDiscardFromBack());
      },
      child: Scaffold(
      appBar: AppBar(title: const Text('Box / Property Boundary')),
      body: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                Listener(
                  onPointerMove: (event) => _updateDrag(event.localPosition),
                  onPointerUp: (_) {
                    if (_draggingCornerIdx != null) {
                      setState(() => _draggingCornerIdx = null);
                    }
                  },
                  onPointerCancel: (_) {
                    if (_draggingCornerIdx != null) {
                      setState(() => _draggingCornerIdx = null);
                    }
                  },
                  child: FlutterMap(
                    mapController: _mapController,
                    options: MapOptions(
                      initialCenter: _mapCenter,
                      initialZoom: _mapZoom,
                      onTap: _onMapTap,
                      interactionOptions: InteractionOptions(
                        flags: _editMode
                            ? (InteractiveFlag.all &
                                ~InteractiveFlag.drag &
                                ~InteractiveFlag.flingAnimation)
                            : InteractiveFlag.all,
                      ),
                    ),
                    children: [
                      TileLayer(
                        urlTemplate: MapTileDefaults.satellite(kUsgsImageryUrlTemplate),
                        userAgentPackageName: MapTileDefaults.userAgent,
                        errorImage: MapTileDefaults.offlineTileImage,
                        evictErrorTileStrategy:
                            EvictErrorTileStrategy.notVisibleRespectMargin,
                      ),
                      if (rect.length >= 4)
                        PolygonLayer(
                          polygons: [
                            Polygon(
                              points: rect,
                              color: const Color(0xFF1565C0)
                                  .withValues(alpha: 0.16),
                              borderColor: _editMode
                                  ? Colors.amber
                                  : const Color(0xFF1565C0),
                              borderStrokeWidth: _editMode ? 3 : 2.5,
                              isFilled: true,
                            ),
                          ],
                        ),
                      if (_corners.isNotEmpty)
                        MarkerLayer(
                          markers: _corners.asMap().entries.map((entry) {
                            final idx = entry.key;
                            final size = _editMode ? 52.0 : 36.0;
                            return Marker(
                              point: entry.value,
                              width: size,
                              height: size,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onPanStart: _editMode
                                    ? (_) => setState(
                                        () => _draggingCornerIdx = idx)
                                    : null,
                                onPanEnd: _editMode
                                    ? (_) => setState(
                                        () => _draggingCornerIdx = null)
                                    : null,
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: idx == 0
                                        ? const Color(0xFF1565C0)
                                        : const Color(0xFF00796B),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                        color: _editMode
                                            ? Colors.amber
                                            : Colors.white,
                                        width: _editMode ? 3 : 2),
                                  ),
                                  child: Center(
                                    child: Text(
                                      '${idx + 1}',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: _editMode ? 16 : 14,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                    ],
                  ),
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
                              instruction,
                              style:
                                  const TextStyle(fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Corners: ${_corners.length}/2',
                              style: TextStyle(
                                fontSize: 13,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            if (_corners.length == 2) ...[
                              const SizedBox(height: 8),
                              ElevatedButton.icon(
                                icon: Icon(
                                    _editMode ? Icons.check : Icons.open_with),
                                label: Text(
                                    _editMode ? 'Done' : 'Adjust corners'),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor:
                                      _editMode ? Colors.green : Colors.blue,
                                  foregroundColor: Colors.white,
                                  minimumSize: const Size(140, 48),
                                ),
                                onPressed: () {
                                  setState(() {
                                    _editMode = !_editMode;
                                    _draggingCornerIdx = null;
                                  });
                                },
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          _BoundaryBottomBar(
            bufferFeet: _bufferFeet,
            onBufferChanged: _isSaving
                ? null
                : (v) => setState(() {
                      _bufferFeet = v;
                      _hasUnsavedChanges = true;
                    }),
            bufferNote: null,
            secondaryLabel: 'Clear',
            onSecondary:
                (_isSaving || _corners.isEmpty) ? null : _clearCorners,
            primaryLabel: 'Save',
            onPrimary:
                (_isSaving || _corners.length < 2) ? null : _saveBoundary,
            isSaving: _isSaving,
            primaryColor: const Color(0xFF1565C0),
          ),
        ],
      ),
    ),
    );
  }

  Future<void> _confirmDiscardFromBack() async {
    final discard = await confirmDiscardUnsavedChanges(context);
    if (!mounted || !discard) return;
    setState(() => _hasUnsavedChanges = false);
    Navigator.pop(context, false);
  }
}
