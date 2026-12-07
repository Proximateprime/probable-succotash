import 'package:latlong2/latlong.dart';

/// Represents a single exclusion zone (no-spray area)
class ExclusionZone {
  final String id;
  final List<LatLng> vertices; // Polygon vertices in lat/lng
  final DateTime createdAt;
  final String? notes;

  /// Kind of zone, for example `septic_field` or `exclusion_zone`.
  final String? zoneType;

  /// Friendly name shown to the user, for example "Bee Hive".
  final String? label;

  /// Display colour as a `#RRGGBB` hex string.
  final String? color;

  ExclusionZone({
    required this.id,
    required this.vertices,
    required this.createdAt,
    this.notes,
    this.zoneType,
    this.label,
    this.color,
  });

  /// Convert to GeoJSON geometry format for storage
  Map<String, dynamic> toGeoJSON() {
    final trimmed = notes?.trim();
    final properties = <String, dynamic>{
      if (trimmed != null && trimmed.isNotEmpty) 'note': trimmed,
      if (zoneType != null) 'zone_type': zoneType,
      if (label != null) 'label': label,
      if (color != null) 'color': color,
    };
    return {
      'type': 'Polygon',
      'coordinates': [
        vertices.map((point) => [point.longitude, point.latitude]).toList(),
      ],
      if (properties.isNotEmpty) 'properties': properties,
    };
  }

  /// Preferred storage object for exclusion_zones jsonb array.
  ///
  /// [zoneType] is only a default: a zone that already knows its own type
  /// (for example one walked as a septic field) keeps it.
  Map<String, dynamic> toStorageMap({String? zoneType}) {
    final trimmed = notes?.trim();
    final ownType = this.zoneType;
    final resolvedType = (ownType != null && ownType.isNotEmpty)
        ? ownType
        : (zoneType ?? 'exclusion_zone');
    final ownLabel = label?.trim();
    final ownColor = color?.trim();
    return {
      'polygon': {
        'type': 'Polygon',
        'coordinates': [
          vertices.map((point) => [point.longitude, point.latitude]).toList(),
        ],
      },
      'zone_type': resolvedType,
      if (ownLabel != null && ownLabel.isNotEmpty) 'label': ownLabel,
      if (ownColor != null && ownColor.isNotEmpty) 'color': ownColor,
      if (trimmed != null && trimmed.isNotEmpty) 'note': trimmed,
    };
  }

  /// Convert to serializable map for JSON storage
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'vertices':
          vertices.map((p) => {'lat': p.latitude, 'lon': p.longitude}).toList(),
      'created_at': createdAt.toIso8601String(),
      'notes': notes,
      if (zoneType != null) 'zone_type': zoneType,
      if (label != null) 'label': label,
      if (color != null) 'color': color,
    };
  }

  /// Create from stored JSON format. Vertices that are not numbers are
  /// skipped instead of crashing.
  static ExclusionZone fromJson(Map<String, dynamic> json) {
    final vertices = <LatLng>[];
    final rawVertices = json['vertices'];
    if (rawVertices is List) {
      for (final v in rawVertices) {
        if (v is! Map) continue;
        final lat = v['lat'];
        final lon = v['lon'];
        if (lat is num && lon is num) {
          vertices.add(LatLng(lat.toDouble(), lon.toDouble()));
        }
      }
    }

    final createdRaw = json['created_at'];
    final createdAt =
        (createdRaw is String ? DateTime.tryParse(createdRaw) : null) ??
            DateTime.now();

    return ExclusionZone(
      id: json['id']?.toString() ??
          DateTime.now().millisecondsSinceEpoch.toString(),
      vertices: vertices,
      createdAt: createdAt,
      notes: _cleanString(json['notes']),
      zoneType: _cleanString(json['zone_type']),
      label: _cleanString(json['label']),
      color: _cleanString(json['color']),
    );
  }

  /// Create from GeoJSON polygon geometry or from a storage map
  /// (`{polygon, zone_type, label, color, note}`).
  ///
  /// Never throws: malformed coordinates give a zone with fewer vertices, so
  /// callers should skip zones with fewer than 3 vertices (see
  /// [tryFromGeoJSON]).
  static ExclusionZone fromGeoJSON(Map<String, dynamic> geojson, {String? id}) {
    final rawPolygon = geojson['polygon'];
    final source = (rawPolygon is Map)
        ? Map<String, dynamic>.from(rawPolygon)
        : geojson;

    final vertices = <LatLng>[];
    final coordinates = source['coordinates'];
    if (coordinates is List && coordinates.isNotEmpty) {
      final ring = coordinates.first;
      if (ring is List) {
        for (final coord in ring) {
          if (coord is List && coord.length >= 2) {
            final lng = coord[0];
            final lat = coord[1];
            if (lng is num && lat is num) {
              vertices.add(LatLng(lat.toDouble(), lng.toDouble()));
            }
          }
        }
      }
    }

    final rawProps = source['properties'];
    final props = rawProps is Map
        ? Map<String, dynamic>.from(rawProps)
        : const <String, dynamic>{};

    String? read(String key) =>
        _cleanString(geojson[key]) ?? _cleanString(props[key]);

    return ExclusionZone(
      id: id ?? DateTime.now().millisecondsSinceEpoch.toString(),
      vertices: vertices,
      createdAt: DateTime.now(),
      notes: read('note'),
      zoneType: read('zone_type'),
      label: read('label'),
      color: read('color'),
    );
  }

  /// Like [fromGeoJSON] but returns null for zones that cannot form a
  /// polygon (fewer than 3 usable vertices, or anything unexpected).
  static ExclusionZone? tryFromGeoJSON(Map<String, dynamic> geojson,
      {String? id}) {
    try {
      final zone = fromGeoJSON(geojson, id: id);
      return zone.vertices.length >= 3 ? zone : null;
    } catch (_) {
      return null;
    }
  }

  static String? _cleanString(dynamic value) {
    if (value == null) return null;
    final text = value.toString().trim();
    return text.isEmpty ? null : text;
  }
}
