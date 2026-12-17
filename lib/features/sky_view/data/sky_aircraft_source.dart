import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../weather/domain/models/coarse_location.dart';
import 'sky_aircraft.dart';
import 'sky_sensors.dart';

/// Nautical miles around the cell. A plane at 35,000 ft this far out sits
/// about 7° up; anything further is a dot on the horizon.
const aircraftQueryRadiusNm = 40;

/// Seconds between requests while the layer is on and the map is showing.
/// adsb.lol allows 500 keyless requests a day per IP: two hours of watching.
const aircraftRefresh = Duration(seconds: 15);

/// The public feed's host, shown in the app's attribution and privacy text.
const aircraftFeedHost = 'api.adsb.lol';

/// Where Sky View gets aircraft from. One call returns everything within
/// [aircraftQueryRadiusNm] of the centre of [cell].
abstract class AircraftSource {
  Future<AircraftSnapshot> fetch(CoarseLocation cell, {CancelToken? cancel});
}

/// adsb.lol's open API, straight from the phone.
///
/// Its own Dio, with no interceptors: the app's API client carries wallet
/// session headers that must never reach a third party. The request names only
/// the 0.1° cell, written with exactly one decimal.
class AdsbLolAircraftSource implements AircraftSource {
  final Dio _dio;
  final DateTime Function() _clock;

  AdsbLolAircraftSource({Dio? dio, DateTime Function()? clock})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 8),
              sendTimeout: const Duration(seconds: 8),
              followRedirects: false,
            ),
          ),
      _clock = clock ?? DateTime.now;

  static Uri pointUri(CoarseLocation cell) => Uri.https(
    aircraftFeedHost,
    '/v2/point/${cell.latitude.toStringAsFixed(1)}'
    '/${cell.longitude.toStringAsFixed(1)}/$aircraftQueryRadiusNm',
  );

  @override
  Future<AircraftSnapshot> fetch(
    CoarseLocation cell, {
    CancelToken? cancel,
  }) async {
    final response = await _dio.getUri<String>(
      pointUri(cell),
      cancelToken: cancel,
      // Text, decoded here only on a 200: an error page is not JSON.
      options: Options(
        validateStatus: (_) => true,
        responseType: ResponseType.plain,
      ),
    );
    final status = response.statusCode ?? 0;
    if (status == 429) {
      throw AircraftRateLimited(
        _retryAfter(response.headers.value('retry-after')),
      );
    }
    if (status != 200) throw AircraftFeedError(status);
    return AircraftSnapshot(
      _clock().toUtc(),
      parseReadsbAircraft(_decode(response.data)),
    );
  }

  static Object? _decode(String? text) {
    if (text == null) return null;
    try {
      return jsonDecode(text);
    } on FormatException {
      return null;
    }
  }

  /// Seconds only; anything else waits an hour. Never less than a minute.
  static Duration _retryAfter(String? header) {
    final seconds = int.tryParse(header?.trim() ?? '');
    if (seconds == null) return const Duration(hours: 1);
    return Duration(seconds: seconds.clamp(60, 24 * 3600));
  }
}

/// The feed's daily allowance for this phone's network is used up: 500
/// requests a day per IP without a key (adsb.lol, December 2026).
class AircraftRateLimited implements Exception {
  final Duration retryAfter;
  const AircraftRateLimited(this.retryAfter);
  @override
  String toString() => 'AircraftRateLimited($retryAfter)';
}

class AircraftFeedError implements Exception {
  final int status;
  const AircraftFeedError(this.status);
  @override
  String toString() => 'AircraftFeedError($status)';
}

/// Overridden in tests with a fixture source; nothing is fetched unless the
/// layer is switched on.
final skyAircraftSourceProvider = Provider<AircraftSource>(
  (ref) => AdsbLolAircraftSource(clock: ref.read(skyClockProvider)),
);
