import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:satellite_observer/satellite_observer.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// CelesTrak updates its element sets every two hours and asks for one
/// download per update at most.
const satelliteRefresh = Duration(hours: 2);

/// Elements older than this are too far out for SGP4 to place on a sky map.
const satelliteMaxElementAge = Duration(days: 30);

/// The groups shown: crewed stations, then CelesTrak's "100 (or so)
/// brightest".
const satelliteGroups = ['stations', 'visual'];

const satelliteFeedHost = 'celestrak.org';

const satelliteAttribution = 'Orbital data: CelesTrak (celestrak.org).';

/// One satellite's orbit, parsed and checked.
class SatelliteElements {
  final String name;

  /// NORAD catalog number, as printed in the element set.
  final String norad;
  final GpElements elements;
  const SatelliteElements(this.name, this.norad, this.elements);
}

/// Three-line element sets (name, line 1, line 2). A malformed set is skipped,
/// never guessed; a satellite in two groups is kept once.
List<SatelliteElements> parseTle(String text) {
  final lines = text
      .split(RegExp(r'\r?\n'))
      .map((l) => l.trimRight())
      .where((l) => l.isNotEmpty)
      .toList();
  final out = <SatelliteElements>[];
  final seen = <String>{};
  for (var i = 0; i + 2 < lines.length; i++) {
    final name = lines[i], one = lines[i + 1], two = lines[i + 2];
    if (!one.startsWith('1 ') || !two.startsWith('2 ')) continue;
    if (name.startsWith('1 ') || name.startsWith('2 ')) continue;
    if (one.length < 69 || two.length < 69) continue;
    final norad = one.substring(2, 7).trim();
    if (norad.isEmpty || two.substring(2, 7).trim() != norad) continue;
    try {
      final elements = GpElements.fromTle(one, two, name: name.trim());
      if (seen.add(norad)) {
        out.add(SatelliteElements(name.trim(), norad, elements));
      }
      i += 2;
    } on SatelliteObserverException {
      continue;
    } on FormatException {
      continue;
    } on RangeError {
      continue;
    }
  }
  return out;
}

/// A non-200 answer. CelesTrak firewalls clients that keep asking after
/// errors, so the caller must wait before trying again.
class SatelliteFeedError implements Exception {
  final int status;
  const SatelliteFeedError(this.status);

  /// 500 and 503 mean "wait at least 15 minutes"; anything else (403, 404,
  /// a redirect) will not fix itself soon.
  Duration get wait => status == 500 || status == 503 || status == 0
      ? const Duration(minutes: 15)
      : satelliteRefresh;

  @override
  String toString() => 'SatelliteFeedError($status)';
}

/// Where Sky View gets orbits. The request names a group, never a place.
abstract class SatelliteSource {
  Future<String> fetchGroup(String group, {CancelToken? cancel});
}

/// CelesTrak's GP query, from the phone. Its own Dio with no interceptors, so
/// the app's session headers cannot reach a third party.
class CelestrakSatelliteSource implements SatelliteSource {
  final Dio _dio;
  CelestrakSatelliteSource({Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 15),
              sendTimeout: const Duration(seconds: 10),
              followRedirects: false,
            ),
          );

  static Uri groupUri(String group) => Uri.https(
    satelliteFeedHost,
    '/NORAD/elements/gp.php',
    {'GROUP': group, 'FORMAT': 'TLE'},
  );

  @override
  Future<String> fetchGroup(String group, {CancelToken? cancel}) async {
    final response = await _dio.getUri<String>(
      groupUri(group),
      cancelToken: cancel,
      options: Options(
        validateStatus: (_) => true,
        responseType: ResponseType.plain,
      ),
    );
    final status = response.statusCode ?? 0;
    if (status != 200) throw SatelliteFeedError(status);
    return response.data ?? '';
  }
}

final skySatelliteSourceProvider = Provider<SatelliteSource>(
  (ref) => CelestrakSatelliteSource(),
);

const _tleKey = 'sky_view.satellite_tle';
const _fetchedKey = 'sky_view.satellite_fetched_at';
const _blockedKey = 'sky_view.satellite_blocked_until';

/// The orbits on hand and when they were fetched.
class SatelliteCatalog {
  final List<SatelliteElements> satellites;
  final DateTime fetchedAt;
  const SatelliteCatalog(this.satellites, this.fetchedAt);
}

enum SatelliteProblem { unavailable }

/// Keeps the downloaded element sets on the phone and asks CelesTrak at most
/// once per [satelliteRefresh], and not at all while a failure's wait runs.
class SatelliteCatalogLoader {
  final SatelliteSource source;
  SatelliteCatalogLoader(this.source);

  /// Requests made, for tests.
  int requests = 0;

  /// The best catalog available at [now]: the cache when fresh, otherwise a
  /// new download, otherwise a stale cache. The problem is set when a
  /// download was needed and failed or is held back.
  Future<(SatelliteCatalog?, SatelliteProblem?)> load(
    DateTime now, {
    CancelToken? cancel,
  }) async {
    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (_) {
      prefs = null;
    }
    final cached = _cached(prefs);
    if (cached != null) {
      final age = now.difference(cached.fetchedAt);
      if (!age.isNegative && age < satelliteRefresh) return (cached, null);
    }
    var blocked = DateTime.tryParse(prefs?.getString(_blockedKey) ?? '');
    // No wait is longer than [satelliteRefresh]; a later one means the clock
    // was set back, so cut it down and store the cut.
    final latest = now.add(satelliteRefresh);
    if (blocked != null && blocked.isAfter(latest)) {
      blocked = latest;
      await prefs?.setString(_blockedKey, latest.toIso8601String());
    }
    if (blocked != null && now.isBefore(blocked)) {
      return (cached, SatelliteProblem.unavailable);
    }
    final texts = <String>[];
    try {
      for (final group in satelliteGroups) {
        requests++;
        texts.add(await source.fetchGroup(group, cancel: cancel));
      }
    } on SatelliteFeedError catch (e) {
      await prefs?.setString(_blockedKey, now.add(e.wait).toIso8601String());
      return (cached, SatelliteProblem.unavailable);
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) return (cached, null);
      await prefs?.setString(
        _blockedKey,
        now.add(const Duration(minutes: 15)).toIso8601String(),
      );
      return (cached, SatelliteProblem.unavailable);
    }
    final text = texts.join('\n');
    final parsed = parseTle(text);
    if (parsed.isEmpty) {
      await prefs?.setString(
        _blockedKey,
        now.add(satelliteRefresh).toIso8601String(),
      );
      return (cached, SatelliteProblem.unavailable);
    }
    await prefs?.setString(_tleKey, text);
    await prefs?.setString(_fetchedKey, now.toIso8601String());
    await prefs?.remove(_blockedKey);
    return (SatelliteCatalog(parsed, now), null);
  }

  SatelliteCatalog? _cached(SharedPreferences? prefs) {
    final text = prefs?.getString(_tleKey);
    final at = DateTime.tryParse(prefs?.getString(_fetchedKey) ?? '');
    if (text == null || at == null) return null;
    final parsed = parseTle(text);
    return parsed.isEmpty ? null : SatelliteCatalog(parsed, at.toUtc());
  }
}
