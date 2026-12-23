import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/api_constants.dart';
import '../../../../core/errors/dio_error_mapper.dart';
import '../../../../core/errors/failures.dart';
import '../../../../services/api/api_client.dart';
import '../../../calibration/data/station_calibration.dart'
    show stationAliasFormat;

/// What the server says about a station's readings. It calls a station live
/// when its newest reading is at most 15 minutes old.
enum PublicStationStatus { live, offline, noReadings, unknown }

/// One station of the public list. The list also carries a coarse position;
/// this screen has no use for it, so it is not kept.
class PublicStation {
  const PublicStation({
    required this.alias,
    required this.name,
    required this.status,
    this.lastReadingAt,
  });

  /// `st_` and 12 hex digits: the station's only public id.
  final String alias;
  final String name;
  final PublicStationStatus status;
  final DateTime? lastReadingAt;
}

class PublicStationList {
  const PublicStationList(this.stations, {required this.hasMore});

  final List<PublicStation> stations;

  /// The server has more stations than it sent. The public edge admits no
  /// paging, so the rest cannot be asked for.
  final bool hasMore;
}

/// One reading. A null value was not measured, or not reported.
class PublicReading {
  const PublicReading({
    required this.at,
    this.temperatureC,
    this.humidityPct,
    this.pressureHpa,
    this.windSpeedMs,
    this.synthetic = false,
  });

  final DateTime? at;
  final double? temperatureC;
  final double? humidityPct;
  final double? pressureHpa;
  final double? windSpeedMs;

  /// The node marked this reading as made for a test, not measured.
  final bool synthetic;
}

const _unreadable = ServerFailure('The answer could not be read.');

/// The server had no way to read this station's readings just now.
const stationReadingsUnavailable = ServerFailure(
  'The server could not read this station\'s readings. There may be some that cannot be shown.',
);

/// The public server answers 404 for a read it has switched off.
const stationReadsOff = NotAvailableFailure(
  'This server does not publish its stations at the moment.',
  statusCode: 404,
);

/// The server knows no station with this alias.
class UnknownStation implements Exception {
  const UnknownStation();
}

/// `GET /weather/stations`, the public list. Throws a [Failure].
final publicStationsProvider = FutureProvider.autoDispose<PublicStationList>((
  ref,
) async {
  final Map<String, dynamic> body;
  try {
    body = await _get(ref, ApiConstants.weatherStations);
  } on DioException catch (e) {
    if (e.response?.statusCode == 404) throw stationReadsOff;
    rethrow;
  }
  final rows = body['stations'];
  if (rows is! List) throw _unreadable;
  final stations = [for (final row in rows) ?_station(row)];
  if (stations.length != rows.length) throw _unreadable;
  return PublicStationList(stations, hasMore: body['hasMore'] == true);
}, retry: (_, _) => null);

/// `GET /stations/{alias}/observations`: the newest readings, newest first.
/// Throws a [Failure], or [UnknownStation].
final publicStationReadingsProvider = FutureProvider.autoDispose
    .family<List<PublicReading>, String>((ref, alias) async {
      // Anything but an alias could name an owner, and is never sent.
      if (!stationAliasFormat.hasMatch(alias)) throw const UnknownStation();
      final Map<String, dynamic> body;
      try {
        body = await _get(ref, ApiConstants.stationObservations(alias));
      } on DioException catch (e) {
        if (e.response?.statusCode != 404) rethrow;
        // Only the backend itself can say that the station does not exist.
        final answer = e.response?.data;
        final error = answer is Map ? answer['error'] : null;
        throw error is Map && error['code'] == 'STATION_NOT_FOUND'
            ? const UnknownStation()
            : stationReadsOff;
      }
      final unavailable = body['unavailable'];
      if (unavailable is List && unavailable.contains('observations')) {
        throw stationReadingsUnavailable;
      }
      final rows = body['observations'];
      if (rows is! List) throw _unreadable;
      return [
        for (final row in rows)
          if (row is Map) _reading(row) else throw _unreadable,
      ];
    }, retry: (_, _) => null);

/// The failure to show for an error of either provider.
Failure stationFailure(Object error) => switch (error) {
  final Failure failure => failure,
  final DioException e => DioErrorMapper.map(e),
  _ => _unreadable,
};

/// One read with no query, as the public edge requires, and no silent retry:
/// the edge counts the reads of each address.
Future<Map<String, dynamic>> _get(Ref ref, String path) async {
  final response = await ref
      .read(apiClientProvider)
      .dio
      .get<dynamic>(path, options: Options(extra: {'noRetry': true}));
  final body = response.data;
  if (body is! Map<String, dynamic>) throw _unreadable;
  return body;
}

PublicStation? _station(Object? row) {
  if (row is! Map) return null;
  final alias = row['alias'];
  if (alias is! String || !stationAliasFormat.hasMatch(alias)) return null;
  final name = row['name'];
  return PublicStation(
    alias: alias,
    name: name is String && name.trim().isNotEmpty
        ? name.trim()
        : 'Weather station $alias',
    status: switch (row['status']) {
      'live' => PublicStationStatus.live,
      'stale' => PublicStationStatus.offline,
      'registered' => PublicStationStatus.noReadings,
      _ => PublicStationStatus.unknown,
    },
    lastReadingAt: _time(row['lastDataUpdate']),
  );
}

PublicReading _reading(Map<dynamic, dynamic> row) => PublicReading(
  at: _time(row['timestamp']),
  temperatureC: _number(row['temperatureC']),
  // The node may send a separate value that is meant for showing.
  humidityPct: _number(row['displayHumidityPct'] ?? row['humidityPct']),
  pressureHpa: _number(row['pressureHpa']),
  windSpeedMs: _number(row['windSpeedMs']),
  synthetic: row['provenanceClass'] == 'synthetic',
);

DateTime? _time(Object? value) =>
    value is String ? DateTime.tryParse(value) : null;

double? _number(Object? value) =>
    value is num && value.isFinite ? value.toDouble() : null;
