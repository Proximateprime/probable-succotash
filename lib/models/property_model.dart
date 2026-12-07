class Property {
  final String id;
  final String name;
  final String? address;
  final String? notes;
  final String? ownerId;
  final List<String> assignedTo;
  final Map<String, dynamic>? mapGeojson;
  final String? orthomosaicUrl;
  final List<Map<String, dynamic>>? exclusionZones; // GeoJSON polygons
  final List<Map<String, dynamic>>? specialZones; // Named special zones
  final Map<String, dynamic>? outerBoundary; // GeoJSON polygon
  final String? boundaryMode; // walked_perimeter | property_only | between_property_and_walked
  final double? outerBoundaryBufferFeet;
  final dynamic recommendedPath; // Optional guidance path (GeoJSON or list)
  final String? treatmentType;
  final DateTime? lastApplication;
  final int? frequencyDays;
  final DateTime? nextDue;
  final double? applicationRatePerAcre;
  final String? applicationRateUnit;
  final double? chemicalCostPerUnit;
  final double? defaultTankCapacityGallons;
  final DateTime createdAt;

  Property({
    required this.id,
    required this.name,
    this.address,
    this.notes,
    this.ownerId,
    this.assignedTo = const [],
    this.mapGeojson,
    this.orthomosaicUrl,
    this.exclusionZones,
    this.specialZones,
    this.outerBoundary,
    this.boundaryMode,
    this.outerBoundaryBufferFeet,
    this.recommendedPath,
    this.treatmentType,
    this.lastApplication,
    this.frequencyDays,
    this.nextDue,
    this.applicationRatePerAcre,
    this.applicationRateUnit,
    this.chemicalCostPerUnit,
    this.defaultTankCapacityGallons,
    required this.createdAt,
  });

  bool hasMapData() => mapGeojson != null;
  bool hasOrthomosaic() => orthomosaicUrl != null && orthomosaicUrl!.isNotEmpty;
  bool hasExclusionZones() =>
      exclusionZones != null && exclusionZones!.isNotEmpty;

  /// True when an outer boundary polygon with at least one ring is stored.
  bool hasOuterBoundary() {
    final boundary = outerBoundary;
    if (boundary == null) return false;
    final coordinates = boundary['coordinates'];
    return coordinates is List && coordinates.isNotEmpty;
  }

  /// True when the property has any geometry we can draw zones or a path on:
  /// an imported map or a walked, boxed or tapped outer boundary.
  bool hasDrawableArea() => hasMapData() || hasOuterBoundary();

  /// Outward buffer (feet) already baked into the stored outer boundary.
  ///
  /// Reads the column when present, otherwise the value kept inside the
  /// boundary GeoJSON under `properties.buffer_feet`.
  double get resolvedOuterBoundaryBufferFeet {
    if (outerBoundaryBufferFeet != null) return outerBoundaryBufferFeet!;
    final props = outerBoundary?['properties'];
    if (props is Map) {
      final value = props['buffer_feet'];
      if (value is num) return value.toDouble();
    }
    return 0.0;
  }

  static const Object _keep = Object();

  /// Returns a copy with the given fields replaced. Nullable fields that may
  /// need to be cleared take `Object?` so passing `null` clears them, while
  /// leaving them out keeps the current value.
  Property copyWith({
    String? name,
    Object? address = _keep,
    Object? notes = _keep,
    List<String>? assignedTo,
    Object? mapGeojson = _keep,
    Object? orthomosaicUrl = _keep,
    Object? exclusionZones = _keep,
    Object? specialZones = _keep,
    Object? outerBoundary = _keep,
    Object? boundaryMode = _keep,
    Object? outerBoundaryBufferFeet = _keep,
    Object? recommendedPath = _keep,
    Object? treatmentType = _keep,
    Object? lastApplication = _keep,
    Object? frequencyDays = _keep,
    Object? nextDue = _keep,
    Object? applicationRatePerAcre = _keep,
    Object? applicationRateUnit = _keep,
    Object? chemicalCostPerUnit = _keep,
    Object? defaultTankCapacityGallons = _keep,
  }) {
    T? pick<T>(Object? value, T? current) =>
        identical(value, _keep) ? current : value as T?;

    return Property(
      id: id,
      name: name ?? this.name,
      address: pick<String>(address, this.address),
      notes: pick<String>(notes, this.notes),
      ownerId: ownerId,
      assignedTo: assignedTo ?? this.assignedTo,
      mapGeojson: pick<Map<String, dynamic>>(mapGeojson, this.mapGeojson),
      orthomosaicUrl: pick<String>(orthomosaicUrl, this.orthomosaicUrl),
      exclusionZones: pick<List<Map<String, dynamic>>>(
          exclusionZones, this.exclusionZones),
      specialZones:
          pick<List<Map<String, dynamic>>>(specialZones, this.specialZones),
      outerBoundary:
          pick<Map<String, dynamic>>(outerBoundary, this.outerBoundary),
      boundaryMode: pick<String>(boundaryMode, this.boundaryMode),
      outerBoundaryBufferFeet:
          pick<double>(outerBoundaryBufferFeet, this.outerBoundaryBufferFeet),
      recommendedPath: identical(recommendedPath, _keep)
          ? this.recommendedPath
          : recommendedPath,
      treatmentType: pick<String>(treatmentType, this.treatmentType),
      lastApplication: pick<DateTime>(lastApplication, this.lastApplication),
      frequencyDays: pick<int>(frequencyDays, this.frequencyDays),
      nextDue: pick<DateTime>(nextDue, this.nextDue),
      applicationRatePerAcre:
          pick<double>(applicationRatePerAcre, this.applicationRatePerAcre),
      applicationRateUnit:
          pick<String>(applicationRateUnit, this.applicationRateUnit),
      chemicalCostPerUnit:
          pick<double>(chemicalCostPerUnit, this.chemicalCostPerUnit),
      defaultTankCapacityGallons: pick<double>(
          defaultTankCapacityGallons, this.defaultTankCapacityGallons),
      createdAt: createdAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'address': address,
        'notes': notes,
        'owner_id': ownerId,
        'assigned_to': assignedTo,
        'map_geojson': mapGeojson,
        'orthomosaic_url': orthomosaicUrl,
        'exclusion_zones': exclusionZones,
        'special_zones': specialZones,
        'outer_boundary': outerBoundary,
        'boundary_mode': boundaryMode,
        'outer_boundary_buffer_feet': outerBoundaryBufferFeet,
        'recommended_path': recommendedPath,
        'treatment_type': treatmentType,
        'last_application': lastApplication?.toIso8601String(),
        'frequency_days': frequencyDays,
        'next_due': nextDue?.toIso8601String(),
        'application_rate_per_acre': applicationRatePerAcre,
        'application_rate_unit': applicationRateUnit,
        'chemical_cost_per_unit': chemicalCostPerUnit,
        'default_tank_capacity_gallons': defaultTankCapacityGallons,
        'created_at': createdAt.toIso8601String(),
      };

  static Property fromJson(Map<String, dynamic> json) {
    Map<String, dynamic>? asMap(dynamic value) {
      if (value is Map) {
        return Map<String, dynamic>.from(value);
      }
      return null;
    }

    List<Map<String, dynamic>>? asMapList(dynamic value) {
      if (value is! List) return null;
      final mapped = value
          .whereType<Map>()
          .map((entry) => Map<String, dynamic>.from(entry))
          .toList();
      return mapped;
    }

    DateTime? asDate(dynamic value) {
      if (value == null) return null;
      if (value is DateTime) return value;
      if (value is String && value.trim().isNotEmpty) {
        return DateTime.tryParse(value.trim());
      }
      return null;
    }

    return Property(
      id: json['id'] as String,
      name: json['name'] as String,
      address: json['address'] as String?,
      notes: json['notes'] as String?,
      ownerId: json['owner_id'] as String?,
      assignedTo: List<String>.from(json['assigned_to'] as List? ?? []),
      mapGeojson: asMap(json['map_geojson']),
      orthomosaicUrl: json['orthomosaic_url'] as String?,
      exclusionZones: asMapList(json['exclusion_zones']),
      specialZones: asMapList(json['special_zones']),
      outerBoundary: asMap(json['outer_boundary']),
      boundaryMode: json['boundary_mode'] as String?,
      outerBoundaryBufferFeet: (json['outer_boundary_buffer_feet'] as num?)?.toDouble(),
      recommendedPath: json['recommended_path'],
      treatmentType: json['treatment_type'] as String?,
      lastApplication: asDate(json['last_application']),
      frequencyDays: (json['frequency_days'] as num?)?.toInt(),
      nextDue: asDate(json['next_due']),
        applicationRatePerAcre:
          (json['application_rate_per_acre'] as num?)?.toDouble(),
        applicationRateUnit: json['application_rate_unit'] as String?,
        chemicalCostPerUnit: (json['chemical_cost_per_unit'] as num?)?.toDouble(),
        defaultTankCapacityGallons:
          (json['default_tank_capacity_gallons'] as num?)?.toDouble(),
      createdAt: DateTime.parse(
          json['created_at'] as String? ?? DateTime.now().toIso8601String()),
    );
  }
}

