import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';

import '../theme/netcontrol_theme.dart';

const String weatherCacheBoxName = 'atelier3_weather_cache';

class WeatherPage extends StatefulWidget {
  const WeatherPage({super.key});

  @override
  State<WeatherPage> createState() => _WeatherPageState();
}

class _WeatherPageState extends State<WeatherPage> {
  static const String _geocodingUrl =
      'https://geocoding-api.open-meteo.com/v1/search';
  static const String _forecastUrl = 'https://api.open-meteo.com/v1/forecast';

  late final Box<Map> _cache;
  late final Dio _dio;
  final TextEditingController _cityController = TextEditingController(
    text: 'Sousse',
  );

  Map<String, dynamic>? _weather;
  bool _isLoading = false;
  bool _isOnline = false;
  bool _isUsingCache = false;
  String? _errorMessage;
  DateTime? _lastUpdated;
  String _currentQuery = 'Sousse';

  @override
  void initState() {
    super.initState();
    _cache = Hive.box<Map>(weatherCacheBoxName);
    _dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 10),
        sendTimeout: const Duration(seconds: 8),
        responseType: ResponseType.json,
      ),
    );
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          debugPrint(
            '[Atelier 03][WEATHER REQUEST] ${options.method} ${options.uri}',
          );
          handler.next(options);
        },
        onResponse: (response, handler) {
          debugPrint(
            '[Atelier 03][WEATHER RESPONSE] HTTP ${response.statusCode} ${response.requestOptions.uri}',
          );
          handler.next(response);
        },
        onError: (error, handler) {
          debugPrint(
            '[Atelier 03][WEATHER ERROR] ${error.requestOptions.uri} — ${error.message}',
          );
          handler.next(error);
        },
      ),
    );

    _restoreLatestCache();
    unawaited(_loadWeather(_cityController.text));
  }

  @override
  void dispose() {
    _cityController.dispose();
    _dio.close(force: true);
    super.dispose();
  }

  List<Map<String, dynamic>> get _history {
    final records = _cache.values
        .map((value) => Map<String, dynamic>.from(value))
        .toList();
    records.sort((a, b) => _savedAt(b).compareTo(_savedAt(a)));
    return records;
  }

  DateTime _savedAt(Map<String, dynamic> item) {
    final value = item['saved_at'];
    if (value is String) {
      return DateTime.tryParse(value) ?? DateTime.fromMillisecondsSinceEpoch(0);
    }
    return DateTime.fromMillisecondsSinceEpoch(0);
  }

  void _restoreLatestCache() {
    final records = _history;
    if (records.isEmpty) return;
    final latest = records.first;
    _weather = latest;
    _currentQuery = (latest['city'] ?? 'Sousse').toString();
    _cityController.text = _currentQuery;
    _lastUpdated = _savedAt(latest);
    _isUsingCache = true;
    _isOnline = false;
  }

  double _number(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse('$value') ?? 0;
  }

  int _integer(dynamic value) {
    if (value is num) return value.toInt();
    return int.tryParse('$value') ?? 0;
  }

  Future<void> _loadWeather(String rawCity) async {
    final city = rawCity.trim();
    if (city.length < 2 || _isLoading) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _currentQuery = city;
    });

    try {
      final geoResponse = await _dio.get<dynamic>(
        _geocodingUrl,
        queryParameters: {
          'name': city,
          'count': 5,
          'language': 'fr',
          'format': 'json',
        },
      );
      final geoBody = Map<String, dynamic>.from(geoResponse.data as Map);
      final results = geoBody['results'];
      if (results is! List || results.isEmpty) {
        throw StateError('Aucune ville trouvée pour « $city ».');
      }

      // Open-Meteo classe généralement les correspondances les plus pertinentes
      // en premier. L'utilisateur peut préciser la recherche (ex. Sousse, TN).
      final place = Map<String, dynamic>.from(results.first as Map);
      final latitude = _number(place['latitude']);
      final longitude = _number(place['longitude']);
      final cityName = (place['name'] ?? city).toString();
      final country = (place['country'] ?? '').toString();
      final admin1 = (place['admin1'] ?? '').toString();

      final forecastResponse = await _dio.get<dynamic>(
        _forecastUrl,
        queryParameters: {
          'latitude': latitude,
          'longitude': longitude,
          'current': 'temperature_2m,relative_humidity_2m,apparent_temperature,is_day,precipitation,weather_code,wind_speed_10m',
          'daily': 'weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max',
          'timezone': 'auto',
          'forecast_days': 5,
          'temperature_unit': 'celsius',
          'wind_speed_unit': 'kmh',
        },
      );

      final forecast = Map<String, dynamic>.from(forecastResponse.data as Map);
      final current = Map<String, dynamic>.from(forecast['current'] as Map);
      final daily = Map<String, dynamic>.from(forecast['daily'] as Map);
      final savedAt = DateTime.now();
      final record = <String, dynamic>{
        'city': cityName,
        'country': country,
        'admin1': admin1,
        'latitude': latitude,
        'longitude': longitude,
        'timezone': forecast['timezone']?.toString() ?? '',
        'current': current,
        'daily': daily,
        'saved_at': savedAt.toIso8601String(),
        'source': 'API',
      };

      // Hive integer keys are limited to unsigned 32-bit values.
      // add() allocates a safe auto-increment key (0, 1, 2, ...).
      await _cache.add(record);
      await _trimCache();
      if (!mounted) return;
      setState(() {
        _weather = record;
        _lastUpdated = savedAt;
        _isOnline = true;
        _isUsingCache = false;
        _isLoading = false;
        _errorMessage = null;
        _currentQuery = cityName;
        _cityController.text = cityName;
      });
    } on DioException catch (error) {
      _showCachedOrError(city, error.message ?? 'API météo indisponible.');
    } catch (error) {
      _showCachedOrError(city, error.toString());
    }
  }

  void _showCachedOrError(String city, String message) {
    if (!mounted) return;
    final normalizedQuery = city.toLowerCase().split(',').first.trim();
    final matching = _history.where((item) {
      final savedCity = (item['city'] ?? '').toString().toLowerCase();
      return savedCity == normalizedQuery ||
          savedCity.startsWith(normalizedQuery);
    }).toList();
    final cached = matching.isEmpty ? null : matching.first;
    setState(() {
      _isLoading = false;
      _isOnline = false;
      _errorMessage = message;
      if (cached != null) {
        _weather = cached;
        _lastUpdated = _savedAt(cached);
        _isUsingCache = true;
      } else {
        _weather = null;
        _lastUpdated = null;
        _isUsingCache = false;
      }
    });
  }

  Future<void> _trimCache() async {
    final records = _cache.keys.toList()
      ..sort((a, b) => int.parse('$a').compareTo(int.parse('$b')));
    while (records.length > 30) {
      await _cache.delete(records.removeAt(0));
    }
  }

  Future<void> _clearHistory() async {
    await _cache.clear();
    if (!mounted) return;
    setState(() {
      if (_isUsingCache) _weather = null;
      _isUsingCache = false;
      _lastUpdated = _isOnline ? _lastUpdated : null;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Historique météo local supprimé.')),
    );
  }

  String _description(int code) {
    if (code == 0) return 'Ciel dégagé';
    if (code == 1) return 'Principalement dégagé';
    if (code == 2) return 'Partiellement nuageux';
    if (code == 3) return 'Couvert';
    if (code == 45 || code == 48) return 'Brouillard';
    if ([51, 53, 55, 56, 57].contains(code)) return 'Bruine';
    if ([61, 63, 65, 66, 67].contains(code)) return 'Pluie';
    if ([71, 73, 75, 77, 85, 86].contains(code)) return 'Neige';
    if ([80, 81, 82].contains(code)) return 'Averses';
    if ([95, 96, 99].contains(code)) return 'Orage';
    return 'Conditions météo';
  }

  IconData _weatherIcon(int code, {bool isDay = true}) {
    if (code == 0)
      return isDay ? Icons.wb_sunny_rounded : Icons.nightlight_round;
    if (code == 1 || code == 2) return Icons.cloud_queue_rounded;
    if (code == 3) return Icons.cloud_rounded;
    if (code == 45 || code == 48) return Icons.blur_on_rounded;
    if ([51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 80, 81, 82].contains(code)) {
      return Icons.water_drop_rounded;
    }
    if ([71, 73, 75, 77, 85, 86].contains(code)) return Icons.ac_unit_rounded;
    if ([95, 96, 99].contains(code)) return Icons.thunderstorm_rounded;
    return Icons.cloud_outlined;
  }

  String _dateLabel(String raw) {
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return raw;
    const days = ['Lun', 'Mar', 'Mer', 'Jeu', 'Ven', 'Sam', 'Dim'];
    return days[parsed.weekday - 1];
  }

  String _formatSavedAt(DateTime? value) {
    if (value == null) return 'Aucune donnée enregistrée';
    final date = value.toLocal();
    final day = date.day.toString().padLeft(2, '0');
    final month = date.month.toString().padLeft(2, '0');
    final hour = date.hour.toString().padLeft(2, '0');
    final minute = date.minute.toString().padLeft(2, '0');
    return '$day/$month/${date.year} à $hour:$minute';
  }

  Map<String, dynamic> get _current =>
      Map<String, dynamic>.from((_weather?['current'] as Map?) ?? {});

  Map<String, dynamic> get _daily =>
      Map<String, dynamic>.from((_weather?['daily'] as Map?) ?? {});

  List<dynamic> _list(String key) {
    final value = _daily[key];
    return value is List ? value : const [];
  }

  @override
  Widget build(BuildContext context) {
    final current = _current;
    final code = _integer(current['weather_code']);
    final isDay = _integer(current['is_day']) == 1;
    final dataExists = _weather != null && current.isNotEmpty;
    final width = MediaQuery.sizeOf(context).width;
    final horizontal = width < 600 ? 16.0 : 28.0;

    return Scaffold(
      backgroundColor: context.netColors.background,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(horizontal, 14, horizontal, 12),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Retour au dashboard',
                    onPressed: () => context.go('/'),
                    icon: Icon(
                      Icons.arrow_back_rounded,
                      color: context.netColors.text,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Météo',
                          style: TextStyle(
                            color: context.netColors.text,
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          'Prévisions météo • API REST • cache local hors ligne',
                          style: TextStyle(
                            color: context.netColors.muted,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const ThemeModeToggle(),
                  IconButton(
                    tooltip: 'Actualiser la météo',
                    onPressed: _isLoading
                        ? null
                        : () => _loadWeather(_cityController.text),
                    icon: _isLoading
                        ? SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: context.netColors.accent,
                            ),
                          )
                        : Icon(
                            Icons.refresh_rounded,
                            color: context.netColors.text,
                          ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(horizontal, 8, horizontal, 28),
                children: [
                  _buildConnectionBanner(),
                  const SizedBox(height: 16),
                  _buildSearchBar(),
                  const SizedBox(height: 16),
                  if (_isLoading && !dataExists)
                    const _WeatherLoadingPanel()
                  else if (!dataExists)
                    _WeatherEmptyPanel(
                      message:
                          _errorMessage ??
                          'Recherchez une ville pour charger la météo.',
                      onRetry: () => _loadWeather(_cityController.text),
                    )
                  else ...[
                    _buildCurrentWeather(current, code, isDay),
                    const SizedBox(height: 16),
                    _buildDetails(current),
                    const SizedBox(height: 22),
                    _buildForecast(),
                  ],
                  const SizedBox(height: 24),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Historique local',
                          style: TextStyle(
                            color: context.netColors.text,
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: _history.isEmpty ? null : _clearHistory,
                        icon: const Icon(
                          Icons.delete_outline_rounded,
                          size: 17,
                        ),
                        label: const Text('Vider'),
                      ),
                    ],
                  ),
                  Text(
                    'Hive conserve les 30 dernières consultations météo sur cet appareil.',
                    style: TextStyle(
                      color: context.netColors.muted,
                      fontSize: 11,
                    ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 220,
                    child: ValueListenableBuilder<Box<Map>>(
                      valueListenable: _cache.listenable(),
                      builder: (context, box, child) {
                        final records = _history;
                        if (records.isEmpty) {
                          return const _WeatherEmptyPanel(
                            message: 'Aucune donnée météo enregistrée.',
                          );
                        }
                        return ListView.separated(
                          itemCount: records.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (context, index) {
                            final record = records[index];
                            final saved = _savedAt(record);
                            final recordCurrent = Map<String, dynamic>.from(
                              (record['current'] as Map?) ?? {},
                            );
                            final temp = _number(
                              recordCurrent['temperature_2m'],
                            );
                            final weatherCode = _integer(
                              recordCurrent['weather_code'],
                            );
                            return Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 13,
                                vertical: 11,
                              ),
                              decoration: BoxDecoration(
                                color: context.netColors.surface,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: context.netColors.border,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    _weatherIcon(weatherCode),
                                    color: context.netColors.blue,
                                    size: 22,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '${record['city'] ?? 'Ville'} · ${_description(weatherCode)}',
                                          style: TextStyle(
                                            color: context.netColors.text,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          _formatSavedAt(saved),
                                          style: TextStyle(
                                            color: context.netColors.muted,
                                            fontSize: 10,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Text(
                                    '${temp.toStringAsFixed(0)}°C',
                                    style: TextStyle(
                                      color: context.netColors.text,
                                      fontSize: 18,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Source météo et recherche de villes : Open-Meteo. En cas de coupure réseau, les dernières données météo sauvegardées dans Hive restent consultables.',
                    style: TextStyle(
                      color: context.netColors.muted,
                      fontSize: 10,
                      height: 1.45,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildConnectionBanner() {
    final color = _isOnline
        ? context.netColors.accent
        : context.netColors.orange;
    final title = _isOnline
        ? 'API disponible — météo actualisée'
        : _isUsingCache
        ? 'Mode hors ligne — données locales'
        : 'API météo indisponible';
    final subtitle = _isOnline
        ? 'Les données viennent de l’API Open-Meteo et sont sauvegardées dans Hive.'
        : _isUsingCache
        ? 'Connexion impossible. La dernière météo enregistrée reste consultable.'
        : (_errorMessage ?? 'Aucune donnée locale disponible pour le moment.');

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        border: Border.all(color: color.withValues(alpha: 0.35)),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            _isOnline ? Icons.cloud_done_rounded : Icons.cloud_off_rounded,
            color: color,
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: color,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: TextStyle(
                    color: context.netColors.muted,
                    fontSize: 11,
                    height: 1.4,
                  ),
                ),
                if (_lastUpdated != null) ...[
                  const SizedBox(height: 5),
                  Text(
                    'Dernière sauvegarde : ${_formatSavedAt(_lastUpdated)}',
                    style: TextStyle(
                      color: context.netColors.muted,
                      fontSize: 10,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchBar() {
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: _cityController,
            style: TextStyle(color: context.netColors.text, fontSize: 13),
            textInputAction: TextInputAction.search,
            onSubmitted: (value) => _loadWeather(value),
            decoration: InputDecoration(
              hintText: 'Rechercher une ville (ex. Sousse, Tunisia)',
              hintStyle: TextStyle(
                color: context.netColors.muted,
                fontSize: 12,
              ),
              prefixIcon: Icon(
                Icons.location_on_outlined,
                color: context.netColors.accent,
                size: 19,
              ),
              filled: true,
              fillColor: context.netColors.surface,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 13,
                vertical: 14,
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: context.netColors.border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: context.netColors.accent),
              ),
            ),
          ),
        ),
        const SizedBox(width: 9),
        SizedBox(
          height: 49,
          child: FilledButton.icon(
            onPressed: _isLoading
                ? null
                : () => _loadWeather(_cityController.text),
            style: FilledButton.styleFrom(
              backgroundColor: context.netColors.accent,
              foregroundColor: context.netColors.buttonText,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(11),
              ),
            ),
            icon: const Icon(Icons.search_rounded, size: 17),
            label: const Text('Chercher'),
          ),
        ),
      ],
    );
  }

  Widget _buildCurrentWeather(
    Map<String, dynamic> current,
    int code,
    bool isDay,
  ) {
    final city = (_weather?['city'] ?? _currentQuery).toString();
    final country = (_weather?['country'] ?? '').toString();
    final admin1 = (_weather?['admin1'] ?? '').toString();
    final place = [
      city,
      admin1,
      country,
    ].where((part) => part.toString().isNotEmpty).join(', ');
    final temp = _number(current['temperature_2m']);
    final apparent = _number(current['apparent_temperature']);
    const unit = '°C';

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [context.netColors.heroStart, context.netColors.heroEnd],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(19),
        border: Border.all(color: context.netColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.location_on_rounded,
                color: context.netColors.accent,
                size: 16,
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  place,
                  style: TextStyle(
                    color: context.netColors.text,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Icon(
                isDay ? Icons.wb_sunny_outlined : Icons.nights_stay_outlined,
                color: context.netColors.orange,
                size: 19,
              ),
            ],
          ),
          const SizedBox(height: 22),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(
                _weatherIcon(code, isDay: isDay),
                color: context.netColors.accent,
                size: 62,
              ),
              const SizedBox(width: 18),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${temp.toStringAsFixed(0)}$unit',
                      style: TextStyle(
                        color: context.netColors.text,
                        fontSize: 48,
                        height: 1,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -2,
                      ),
                    ),
                    const SizedBox(height: 7),
                    Text(
                      _description(code),
                      style: TextStyle(
                        color: context.netColors.text,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Ressenti ${apparent.toStringAsFixed(0)}$unit',
                      style: TextStyle(
                        color: context.netColors.muted,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              if (_isUsingCache)
                const Chip(
                  avatar: Icon(Icons.storage_rounded, size: 14),
                  label: Text('CACHE'),
                  visualDensity: VisualDensity.compact,
                ),
            ],
          ),
          const SizedBox(height: 20),
          Container(height: 1, color: context.netColors.border),
          const SizedBox(height: 13),
          Text(
            'Mis à jour : ${_formatSavedAt(_lastUpdated)}',
            style: TextStyle(color: context.netColors.muted, fontSize: 10),
          ),
        ],
      ),
    );
  }

  Widget _buildDetails(Map<String, dynamic> current) {
    final items = <Widget>[
      _WeatherDetail(
        icon: Icons.water_drop_outlined,
        label: 'Humidité',
        value: '${_integer(current['relative_humidity_2m'])} %',
      ),
      _WeatherDetail(
        icon: Icons.air_rounded,
        label: 'Vent',
        value: '${_number(current['wind_speed_10m']).toStringAsFixed(0)} km/h',
      ),
      _WeatherDetail(
        icon: Icons.opacity_rounded,
        label: 'Précipitations',
        value: '${_number(current['precipitation']).toStringAsFixed(1)} mm',
      ),
      _WeatherDetail(
        icon: Icons.thermostat_rounded,
        label: 'Ressenti',
        value:
            '${_number(current['apparent_temperature']).toStringAsFixed(0)} °C',
      ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 680 ? 4 : 2;
        return GridView.count(
          crossAxisCount: columns,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          crossAxisSpacing: 9,
          mainAxisSpacing: 9,
          childAspectRatio: columns == 4 ? 1.65 : 1.9,
          children: items,
        );
      },
    );
  }

  Widget _buildForecast() {
    final dates = _list('time');
    final codes = _list('weather_code');
    final maxTemps = _list('temperature_2m_max');
    final minTemps = _list('temperature_2m_min');
    final rain = _list('precipitation_probability_max');
    final count = [
      dates.length,
      codes.length,
      maxTemps.length,
      minTemps.length,
    ].reduce((a, b) => a < b ? a : b);

    if (count == 0) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Prévisions sur 5 jours',
          style: TextStyle(
            color: context.netColors.text,
            fontSize: 17,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 11),
        SizedBox(
          height: 150,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: count,
            separatorBuilder: (_, _) => const SizedBox(width: 9),
            itemBuilder: (context, index) {
              final code = _integer(codes[index]);
              final rainChance = index < rain.length
                  ? _integer(rain[index])
                  : 0;
              return Container(
                width: 112,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 13,
                ),
                decoration: BoxDecoration(
                  color: context.netColors.surface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: context.netColors.border),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      _dateLabel(dates[index].toString()),
                      style: TextStyle(
                        color: context.netColors.muted,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Icon(
                      _weatherIcon(code),
                      color: context.netColors.blue,
                      size: 28,
                    ),
                    Text(
                      '${_number(maxTemps[index]).toStringAsFixed(0)}° / ${_number(minTemps[index]).toStringAsFixed(0)}°',
                      style: TextStyle(
                        color: context.netColors.text,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      'Pluie $rainChance %',
                      style: TextStyle(
                        color: context.netColors.muted,
                        fontSize: 10,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _WeatherDetail extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;

  const _WeatherDetail({
    required this.icon,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.netColors.surface,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: context.netColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Icon(icon, color: context.netColors.accent, size: 19),
          Text(
            label,
            style: TextStyle(color: context.netColors.muted, fontSize: 10),
          ),
          Text(
            value,
            style: TextStyle(
              color: context.netColors.text,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _WeatherLoadingPanel extends StatelessWidget {
  const _WeatherLoadingPanel();

  @override
  Widget build(BuildContext context) => Container(
    height: 190,
    decoration: BoxDecoration(
      color: context.netColors.surface,
      borderRadius: BorderRadius.circular(15),
      border: Border.all(color: context.netColors.border),
    ),
    child: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(color: context.netColors.accent),
          SizedBox(height: 12),
          Text(
            'Chargement de la météo…',
            style: TextStyle(color: context.netColors.muted, fontSize: 12),
          ),
        ],
      ),
    ),
  );
}

class _WeatherEmptyPanel extends StatelessWidget {
  final String message;
  final VoidCallback? onRetry;

  const _WeatherEmptyPanel({required this.message, this.onRetry});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: context.netColors.surface,
      borderRadius: BorderRadius.circular(15),
      border: Border.all(color: context.netColors.border),
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.cloud_off_outlined,
          color: context.netColors.orange,
          size: 30,
        ),
        const SizedBox(height: 9),
        Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: context.netColors.muted,
            fontSize: 12,
            height: 1.4,
          ),
        ),
        if (onRetry != null) ...[
          const SizedBox(height: 10),
          TextButton(onPressed: onRetry, child: const Text('Réessayer')),
        ],
      ],
    ),
  );
}
