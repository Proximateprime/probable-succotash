class TrackingPath {
  final double latitude;
  final double longitude;
  final double? accuracy;
  final DateTime timestamp;

  /// True when this point starts a new stretch of path, for example after a
  /// pause or a GPS gap. The hop from the previous point into this one is not
  /// real travel, so it is left out of distance and coverage.
  final bool segmentStart;

  TrackingPath({
    required this.latitude,
    required this.longitude,
    this.accuracy,
    required this.timestamp,
    this.segmentStart = false,
  });

  Map<String, dynamic> toJson() => {
    'latitude': latitude,
    'longitude': longitude,
    'accuracy': accuracy,
    'timestamp': timestamp.toUtc().toIso8601String(),
    // Only written when true so older readers and stored rows stay unchanged.
    if (segmentStart) 'segment_start': true,
  };

  static TrackingPath fromJson(Map<String, dynamic> json) {
    return TrackingPath(
      latitude: (json['latitude'] as num).toDouble(),
      longitude: (json['longitude'] as num).toDouble(),
      accuracy: (json['accuracy'] as num?)?.toDouble(),
      timestamp: DateTime.parse(json['timestamp'] as String).toLocal(),
      segmentStart: json['segment_start'] == true,
    );
  }
}

class CoveragePolygon {
  final List<List<double>> coordinates;
  final double swathWidth;
  final DateTime createdAt;

  CoveragePolygon({
    required this.coordinates,
    required this.swathWidth,
    required this.createdAt,
  });

  Map<String, dynamic> toJson() => {
    'coordinates': coordinates,
    'swath_width': swathWidth,
    'created_at': createdAt.toUtc().toIso8601String(),
  };

  static CoveragePolygon fromJson(Map<String, dynamic> json) {
    return CoveragePolygon(
      coordinates: List<List<double>>.from(
        (json['coordinates'] as List).map((c) => 
          List<double>.from((c as List).map((x) => (x as num).toDouble()))
        )
      ),
      swathWidth: (json['swath_width'] as num).toDouble(),
      createdAt: DateTime.parse(json['created_at'] as String).toLocal(),
    );
  }
}

class TrackingSession {
  final String id;
  final String propertyId;
  final String userId;
  final DateTime startTime;
  final DateTime? endTime;
  final double? coveragePercent;
  final List<TrackingPath> paths;
  final String? proofPdfUrl;
  final double? swathWidthFeet;
  final double? tankCapacityGallons;
  final double? applicationRatePerAcre;
  final String? applicationRateUnit;
  final double? chemicalCostPerUnit;
  final double? overlapPercent;
  final double? overlapSavingsEstimate;
  final double? overlapThreshold;
  final String? partialCompletionReason;
  final Map<String, dynamic>? checklistData;
  /// Seconds actively tracked, pauses left out. Null on older jobs.
  final int? activeSeconds;
  final DateTime createdAt;

  TrackingSession({
    required this.id,
    required this.propertyId,
    required this.userId,
    required this.startTime,
    this.endTime,
    this.coveragePercent,
    this.paths = const [],
    this.proofPdfUrl,
    this.swathWidthFeet,
    this.tankCapacityGallons,
    this.applicationRatePerAcre,
    this.applicationRateUnit,
    this.chemicalCostPerUnit,
    this.overlapPercent,
    this.overlapSavingsEstimate,
    this.overlapThreshold,
    this.partialCompletionReason,
    this.checklistData,
    this.activeSeconds,
    required this.createdAt,
  });

  bool get isActive => endTime == null;

  Map<String, dynamic> toJson() => {
    'id': id,
    'property_id': propertyId,
    'user_id': userId,
    'start_time': startTime.toUtc().toIso8601String(),
    'end_time': endTime?.toUtc().toIso8601String(),
    'coverage_percent': coveragePercent,
    'paths': paths.map((p) => p.toJson()).toList(),
    'proof_pdf_url': proofPdfUrl,
    'swath_width_feet': swathWidthFeet,
    'tank_capacity_gallons': tankCapacityGallons,
    'application_rate_per_acre': applicationRatePerAcre,
    'application_rate_unit': applicationRateUnit,
    'chemical_cost_per_unit': chemicalCostPerUnit,
    'overlap_percent': overlapPercent,
    'overlap_savings_estimate': overlapSavingsEstimate,
    'overlap_threshold': overlapThreshold,
    'partial_completion_reason': partialCompletionReason,
    'checklist_data': checklistData,
    'active_seconds': activeSeconds,
    'created_at': createdAt.toUtc().toIso8601String(),
  };

  static TrackingSession fromJson(Map<String, dynamic> json) {
    return TrackingSession(
      id: json['id'] as String,
      propertyId: json['property_id'] as String,
      userId: json['user_id'] as String,
      startTime: DateTime.parse(json['start_time'] as String).toLocal(),
      endTime: json['end_time'] != null
          ? DateTime.parse(json['end_time'] as String).toLocal()
          : null,
      coveragePercent: (json['coverage_percent'] as num?)?.toDouble(),
      paths: (json['paths'] as List?)?.map((p) => TrackingPath.fromJson(p as Map<String, dynamic>)).toList() ?? [],
      proofPdfUrl: json['proof_pdf_url'] as String?,
      swathWidthFeet: (json['swath_width_feet'] as num?)?.toDouble(),
      tankCapacityGallons: (json['tank_capacity_gallons'] as num?)?.toDouble(),
      applicationRatePerAcre: (json['application_rate_per_acre'] as num?)?.toDouble(),
      applicationRateUnit: json['application_rate_unit'] as String?,
      chemicalCostPerUnit: (json['chemical_cost_per_unit'] as num?)?.toDouble(),
      overlapPercent: (json['overlap_percent'] as num?)?.toDouble(),
      overlapSavingsEstimate: (json['overlap_savings_estimate'] as num?)?.toDouble(),
      overlapThreshold: (json['overlap_threshold'] as num?)?.toDouble(),
      partialCompletionReason: json['partial_completion_reason'] as String?,
      checklistData: json['checklist_data'] is Map
          ? Map<String, dynamic>.from(json['checklist_data'] as Map)
          : null,
      activeSeconds: (json['active_seconds'] as num?)?.toInt(),
      createdAt: json['created_at'] is String
          ? DateTime.parse(json['created_at'] as String).toLocal()
          : DateTime.now(),
    );
  }
}
