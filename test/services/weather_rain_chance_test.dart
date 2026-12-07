import 'package:covertrack/services/weather_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final forecast = <String, dynamic>{
    'hourly': {
      'time': [
        '2026-06-01T00:00',
        '2026-06-01T13:00',
        '2026-06-01T14:00',
        '2026-06-01T15:00',
      ],
      'precipitation_probability': [5, 20, 70, 40],
    },
  };

  test('a quarter hour reading uses its own hour, not midnight', () {
    expect(
        WeatherService.rainChanceForCurrentHour(forecast, '2026-06-01T14:15'),
        70);
  });

  test('an on the hour reading still matches', () {
    expect(
        WeatherService.rainChanceForCurrentHour(forecast, '2026-06-01T15:00'),
        40);
  });

  test('no hourly data means 0, not a crash', () {
    expect(WeatherService.rainChanceForCurrentHour({}, '2026-06-01T14:15'), 0);
  });
}
