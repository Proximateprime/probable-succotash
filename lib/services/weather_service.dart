import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class WeatherSnapshot {
  const WeatherSnapshot({
    required this.temperatureF,
    required this.windMph,
    required this.rainChancePercent,
    required this.weatherCode,
    required this.description,
    required this.fetchedAt,
    this.locationKey,
  });

  final double temperatureF;
  final double windMph;
  final int rainChancePercent;
  final int weatherCode;
  final String description;
  final DateTime fetchedAt;

  /// Rounded location the weather was fetched for (see
  /// [WeatherService.locationKey]). Null for old cache entries.
  final String? locationKey;

  Map<String, dynamic> toJson() {
    return {
      'temperature_f': temperatureF,
      'wind_mph': windMph,
      'rain_chance_percent': rainChancePercent,
      'weather_code': weatherCode,
      'description': description,
      'fetched_at': fetchedAt.toIso8601String(),
      if (locationKey != null) 'location_key': locationKey,
    };
  }

  static WeatherSnapshot? fromJson(Map<String, dynamic> json) {
    final temp = json['temperature_f'];
    final wind = json['wind_mph'];
    final rain = json['rain_chance_percent'];
    final code = json['weather_code'];
    final description = json['description']?.toString();
    final fetchedAtRaw = json['fetched_at']?.toString();

    if (temp is! num ||
        wind is! num ||
        rain is! num ||
        code is! num ||
        description == null ||
        description.isEmpty ||
        fetchedAtRaw == null ||
        fetchedAtRaw.isEmpty) {
      return null;
    }

    final fetchedAt = DateTime.tryParse(fetchedAtRaw);
    if (fetchedAt == null) return null;

    final locationKey = json['location_key']?.toString();

    return WeatherSnapshot(
      temperatureF: temp.toDouble(),
      windMph: wind.toDouble(),
      rainChancePercent: rain.toInt().clamp(0, 100),
      weatherCode: code.toInt(),
      description: description,
      fetchedAt: fetchedAt,
      locationKey:
          (locationKey == null || locationKey.isEmpty) ? null : locationKey,
    );
  }
}

class WeatherFetchResult {
  const WeatherFetchResult({
    required this.snapshot,
    required this.fromCache,
    this.errorMessage,
  });

  final WeatherSnapshot? snapshot;
  final bool fromCache;
  final String? errorMessage;

  bool get isUnavailable => snapshot == null;
}

class WeatherService {
  static const String _cacheKey = 'dashboard_weather_cache_v1';
  static const Duration _maxCacheAge = Duration(hours: 6);

  /// Location rounded to 2 decimals (about 1 km). Cached weather is only
  /// reused for the same rounded spot, so driving to another town never
  /// shows the last town's wind and rain as if it were current.
  static String locationKey(double latitude, double longitude) {
    return '${latitude.toStringAsFixed(2)},${longitude.toStringAsFixed(2)}';
  }

  Future<WeatherFetchResult> fetchWithFallback({
    required double latitude,
    required double longitude,
  }) async {
    if (latitude.abs() > 90 || longitude.abs() > 180) {
      return cachedOrUnavailable(
        reason: 'Live weather unavailable. Showing last known conditions.',
      );
    }

    final key = locationKey(latitude, longitude);

    try {
      final live = await _fetchLiveWithRetry(latitude, longitude);
      final snapshot = WeatherSnapshot(
        temperatureF: live.temperatureF,
        windMph: live.windMph,
        rainChancePercent: live.rainChancePercent,
        weatherCode: live.weatherCode,
        description: live.description,
        fetchedAt: live.fetchedAt,
        locationKey: key,
      );
      await _cacheSnapshot(snapshot);
      return WeatherFetchResult(snapshot: snapshot, fromCache: false);
    } catch (_) {
      final cached = await _loadCachedSnapshot(
        maxAge: _maxCacheAge,
        locationKey: key,
      );
      if (cached != null) {
        return WeatherFetchResult(
          snapshot: cached,
          fromCache: true,
          errorMessage:
              'Live weather unavailable. Showing last known conditions.',
        );
      }

      final stale = await _loadCachedSnapshot(locationKey: key);
      if (stale != null) {
        return WeatherFetchResult(
          snapshot: stale,
          fromCache: true,
          errorMessage:
              'Live weather unavailable. Showing older cached weather.',
        );
      }

      return const WeatherFetchResult(
        snapshot: null,
        fromCache: false,
        errorMessage: 'Weather unavailable right now. Please retry.',
      );
    }
  }

  Future<WeatherFetchResult> cachedOrUnavailable({String? reason}) async {
    final cached = await _loadCachedSnapshot(maxAge: _maxCacheAge);
    if (cached != null) {
      return WeatherFetchResult(
        snapshot: cached,
        fromCache: true,
        errorMessage: reason ?? 'Showing last known weather.',
      );
    }

    final stale = await _loadCachedSnapshot();
    if (stale != null) {
      return WeatherFetchResult(
        snapshot: stale,
        fromCache: true,
        errorMessage: reason ?? 'Showing older cached weather.',
      );
    }

    return WeatherFetchResult(
      snapshot: null,
      fromCache: false,
      errorMessage: reason ?? 'Weather unavailable right now. Please retry.',
    );
  }

  Future<WeatherSnapshot> _fetchLiveWithRetry(
    double latitude,
    double longitude,
  ) async {
    final uri = Uri.parse(
      'https://api.open-meteo.com/v1/forecast'
      '?latitude=${latitude.toStringAsFixed(4)}'
      '&longitude=${longitude.toStringAsFixed(4)}'
      '&current_weather=true'
      '&hourly=precipitation_probability'
      '&temperature_unit=fahrenheit'
      '&wind_speed_unit=mph'
      '&forecast_days=1'
      '&timezone=auto',
    );

    Object? lastError;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final response =
            await http.get(uri).timeout(const Duration(seconds: 8));

        if (response.statusCode == 200) {
          final data = jsonDecode(response.body) as Map<String, dynamic>;
          return _parseSnapshot(data);
        }

        lastError = Exception('Weather API status ${response.statusCode}');
      } catch (e) {
        lastError = e;
      }

      if (attempt < 2) {
        final delayMs = 600 * (1 << attempt);
        await Future<void>.delayed(Duration(milliseconds: delayMs));
      }
    }

    throw lastError ?? Exception('Unknown weather fetch failure');
  }

  WeatherSnapshot _parseSnapshot(Map<String, dynamic> data) {
    final current = data['current_weather'];
    if (current is! Map) {
      throw Exception('Missing current_weather data');
    }

    final temp = current['temperature'];
    final wind = current['windspeed'];
    final code = current['weathercode'];
    final time = current['time']?.toString();

    if (temp is! num || wind is! num || code is! num) {
      throw Exception('Incomplete current weather payload');
    }

    final rainChance = rainChanceForCurrentHour(data, time);

    return WeatherSnapshot(
      temperatureF: temp.toDouble(),
      windMph: wind.toDouble(),
      rainChancePercent: rainChance,
      weatherCode: code.toInt(),
      description: _weatherCodeToDesc(code.toInt()),
      fetchedAt: DateTime.now(),
    );
  }

  /// Rain chance for the hour that holds [currentTime].
  ///
  /// The current reading is stamped to the quarter hour ("2026-06-01T14:15")
  /// while the hourly forecast is on the hour ("2026-06-01T14:00"), so match
  /// on the date and hour only.
  static int rainChanceForCurrentHour(
      Map<String, dynamic> data, String? currentTime) {
    final hourly = data['hourly'];
    if (hourly is! Map) return 0;

    final times = hourly['time'];
    final probs = hourly['precipitation_probability'];
    if (times is! List || probs is! List || times.isEmpty || probs.isEmpty) {
      return 0;
    }

    var index = 0;
    if (currentTime != null && currentTime.length >= 13) {
      final hour = currentTime.substring(0, 13);
      final found = times
          .indexWhere((entry) => entry?.toString().startsWith(hour) ?? false);
      if (found >= 0) {
        index = found;
      }
    }

    if (index >= probs.length) {
      index = probs.length - 1;
    }

    final value = probs[index];
    if (value is num) return value.toInt().clamp(0, 100);
    return 0;
  }

  Future<void> _cacheSnapshot(WeatherSnapshot snapshot) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_cacheKey, jsonEncode(snapshot.toJson()));
    } catch (_) {
      // Caching is best effort; live weather is still shown.
    }
  }

  /// Loads the cached snapshot. When [locationKey] is given, a snapshot
  /// from a different (or unknown) location is ignored.
  Future<WeatherSnapshot?> _loadCachedSnapshot({
    Duration? maxAge,
    String? locationKey,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_cacheKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final snapshot =
          WeatherSnapshot.fromJson(Map<String, dynamic>.from(decoded));
      if (snapshot == null) return null;

      if (locationKey != null && snapshot.locationKey != locationKey) {
        return null;
      }

      if (maxAge != null &&
          DateTime.now().difference(snapshot.fetchedAt) > maxAge) {
        return null;
      }

      return snapshot;
    } catch (_) {
      return null;
    }
  }

  String _weatherCodeToDesc(int code) => describeWeatherCode(code);

  /// Plain label for a WMO weather code (as used by Open-Meteo).
  static String describeWeatherCode(int code) {
    if (code == 0) return 'Clear sky';
    if (code <= 3) return 'Partly cloudy';
    if (code <= 48) return 'Foggy';
    if (code <= 55) return 'Drizzle';
    if (code <= 57) return 'Freezing drizzle';
    if (code <= 65) return 'Rainy';
    if (code <= 67) return 'Freezing rain';
    if (code <= 77) return 'Snowy';
    if (code <= 82) return 'Rain showers';
    if (code <= 86) return 'Snow showers';
    return 'Thunderstorm';
  }
}
