import 'dart:convert';

import 'package:covertrack/services/stripe_service.dart';
import 'package:covertrack/services/supabase_service.dart';
import 'package:covertrack/utils/map_import_validator.dart';
import 'package:flutter_test/flutter_test.dart';

/// A square about [sideMeters] on each side near 40N, as GeoJSON bytes.
List<int> squareGeoJson(double sideMeters) {
  const lat = 40.0;
  const lng = -90.0;
  final dLat = sideMeters / 111034.0;
  final dLng = sideMeters / 85393.0;
  return utf8.encode(jsonEncode({
    'type': 'Polygon',
    'coordinates': [
      [
        [lng, lat],
        [lng + dLng, lat],
        [lng + dLng, lat + dLat],
        [lng, lat + dLat],
        [lng, lat],
      ],
    ],
  }));
}

void main() {
  group('map limit message', () {
    test('says how many maps are used, in plain words', () {
      final message = mapLimitReachedMessage(1, 1);
      expect(message, contains('1 of 1 maps'));
      expect(message, isNot(contains(' - ')));
      expect(message, isNot(contains('tier')));
    });

    test('does not show a negative limit for unlimited plans', () {
      expect(mapLimitReachedMessage(4, -1), isNot(contains('-1')));
    });
  });

  group('map import limits', () {
    test('a small map on the hobby plan is fine', () {
      final result = MapImportValidator.validate(
        tier: 'hobbyist',
        geoFileBytes: squareGeoJson(100), // about 2.5 acres
        geoFileExtension: 'geojson',
      );
      expect(result.isValid, isTrue);
      expect(result.estimatedAreaAcres, closeTo(2.47, 0.1));
    });

    test('too big an area names the size and the limit without dashes', () {
      final result = MapImportValidator.validate(
        tier: 'hobbyist',
        geoFileBytes: squareGeoJson(200), // about 10 acres
        geoFileExtension: 'geojson',
      );
      expect(result.isValid, isFalse);
      expect(result.errorMessage, contains('about 9.9 acres'));
      expect(result.errorMessage, contains('allows 5 acres'));
      expect(result.errorMessage, isNot(contains('-')));
      expect(result.errorMessage, isNot(contains('tier')));
    });

    test('too many bytes counts the image too and rounds up', () {
      final result = MapImportValidator.validate(
        tier: 'hobbyist',
        geoFileBytes: squareGeoJson(10),
        geoFileExtension: 'geojson',
        orthomosaicBytes: List<int>.filled(50 * 1024 * 1024, 0),
      );
      expect(result.isValid, isFalse);
      expect(result.errorMessage, contains('add up to 51 MB'));
      expect(result.errorMessage, contains('allows 50 MB'));
    });
  });

  test('checkout stays off during the free beta', () async {
    expect(StripePaymentService.checkoutDisabled, isTrue);
  });
}
