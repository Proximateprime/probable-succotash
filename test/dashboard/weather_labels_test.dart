import 'package:flutter_test/flutter_test.dart';
import 'package:covertrack/services/weather_service.dart';

void main() {
  group('WeatherService.describeWeatherCode', () {
    test('basic sky conditions', () {
      expect(WeatherService.describeWeatherCode(0), 'Clear sky');
      expect(WeatherService.describeWeatherCode(2), 'Partly cloudy');
      expect(WeatherService.describeWeatherCode(45), 'Foggy');
    });

    test('freezing rain is not called snow', () {
      expect(WeatherService.describeWeatherCode(66), 'Freezing rain');
      expect(WeatherService.describeWeatherCode(67), 'Freezing rain');
    });

    test('snow and snow showers', () {
      expect(WeatherService.describeWeatherCode(71), 'Snowy');
      expect(WeatherService.describeWeatherCode(77), 'Snowy');
      expect(WeatherService.describeWeatherCode(85), 'Snow showers');
      expect(WeatherService.describeWeatherCode(86), 'Snow showers');
    });

    test('rain showers and thunderstorms', () {
      expect(WeatherService.describeWeatherCode(80), 'Rain showers');
      expect(WeatherService.describeWeatherCode(82), 'Rain showers');
      expect(WeatherService.describeWeatherCode(95), 'Thunderstorm');
      expect(WeatherService.describeWeatherCode(99), 'Thunderstorm');
    });
  });

  group('WeatherService.locationKey', () {
    test('nearby points share a cache key', () {
      expect(
        WeatherService.locationKey(35.12341, -97.45678),
        WeatherService.locationKey(35.12049, -97.45501),
      );
    });

    test('a different town gets a different cache key', () {
      expect(
        WeatherService.locationKey(35.12, -97.45),
        isNot(WeatherService.locationKey(35.47, -97.52)),
      );
    });
  });

  group('WeatherSnapshot json', () {
    test('keeps the location key', () {
      final snapshot = WeatherSnapshot(
        temperatureF: 70,
        windMph: 5,
        rainChancePercent: 10,
        weatherCode: 1,
        description: 'Partly cloudy',
        fetchedAt: DateTime(2026, 5, 1, 9),
        locationKey: '35.12,-97.46',
      );
      final restored = WeatherSnapshot.fromJson(snapshot.toJson());
      expect(restored, isNotNull);
      expect(restored!.locationKey, '35.12,-97.46');
    });

    test('old cache entries without a location load with a null key', () {
      final restored = WeatherSnapshot.fromJson({
        'temperature_f': 70,
        'wind_mph': 5,
        'rain_chance_percent': 10,
        'weather_code': 1,
        'description': 'Partly cloudy',
        'fetched_at': '2026-05-01T09:00:00.000',
      });
      expect(restored, isNotNull);
      expect(restored!.locationKey, isNull);
    });
  });
}
