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

String _tleKey(String group) => 'sky_view.satellite_tle.$group';
String _fetchedKey(String group) => 'sky_view.satellite_fetched_at.$group';
const _blockedKey = 'sky_view.satellite_blocked_until';

/// The orbits on hand. [fetchedAt] is the newest group's download time, so it
/// changes whenever any group is refreshed.
class SatelliteCatalog {
  final List<SatelliteElements> satellites;
  final DateTime fetchedAt;
  const SatelliteCatalog(this.satellites, this.fetchedAt);
}

enum SatelliteProblem { unavailable }

/// Phone storage with a memory copy, so the download rules hold even when
/// shared_preferences cannot be opened or written.
class _Store {
  final SharedPreferences? prefs;
  final Map<String, String> memory;
  _Store(this.prefs, this.memory);

  /// Memory first: it holds this run's latest writes even if the phone
  /// store refused one.
  String? get(String key) {
    final remembered = memory[key];
    if (remembered != null) return remembered;
    try {
      return prefs?.getString(key);
    } catch (_) {
      return null;
    }
  }

  Future<void> set(String key, String value) async {
    memory[key] = value;
    try {
      await prefs?.setString(key, value);
    } catch (_) {
      // Memory still holds it for this run of the app.
    }
  }

  Future<void> remove(String key) async {
    memory.remove(key);
    try {
      await prefs?.remove(key);
    } catch (_) {
      // As above.
    }
  }
}

/// Keeps each group's element sets on the phone with its own download time
/// and asks CelesTrak for a group at most once per [satelliteRefresh], and
/// for nothing while a failure's wait runs. A refresh that stops part way
/// (an error or the map closing) keeps the groups that arrived, and the next
/// one asks only for the rest.
class SatelliteCatalogLoader {
  final SatelliteSource source;
  final Future<SharedPreferences> Function() _prefs;

  /// Used when phone storage fails; lives as long as this loader (the app,
  /// through [skySatelliteLoaderProvider]).
  final _memory = <String, String>{};

  SatelliteCatalogLoader(
    this.source, {
    Future<SharedPreferences> Function()? prefs,
  }) : _prefs = prefs ?? SharedPreferences.getInstance;

  /// Requests made, for tests.
  int requests = 0;

  /// The best catalog available at [now]: fresh groups from the cache, due
  /// groups downloaded, stale ones kept when a download fails or is held
  /// back. The problem is set when a download was needed and failed or is
  /// held back.
  Future<(SatelliteCatalog?, SatelliteProblem?)> load(
    DateTime now, {
    CancelToken? cancel,
  }) async {
    SharedPreferences? prefs;
    try {
      prefs = await _prefs();
    } catch (_) {
      prefs = null;
    }
    final store = _Store(prefs, _memory);

    final texts = <String, String>{};
    final due = <String>[];
    DateTime? newest;
    for (final group in satelliteGroups) {
      final text = store.get(_tleKey(group));
      final at = DateTime.tryParse(store.get(_fetchedKey(group)) ?? '');
      if (text != null && at != null) {
        texts[group] = text;
        if (newest == null || at.isAfter(newest)) newest = at.toUtc();
      }
      final age = at == null ? null : now.difference(at);
      final fresh =
          text != null &&
          age != null &&
          !age.isNegative &&
          age < satelliteRefresh;
      if (!fresh) due.add(group);
    }

    SatelliteProblem? problem;
    if (due.isNotEmpty) {
      var blocked = DateTime.tryParse(store.get(_blockedKey) ?? '');
      // No wait is longer than [satelliteRefresh]; a later one means the
      // clock was set back, so cut it down and store the cut.
      final latest = now.add(satelliteRefresh);
      if (blocked != null && blocked.isAfter(latest)) {
        blocked = latest;
        await store.set(_blockedKey, latest.toIso8601String());
      }
      if (blocked != null && now.isBefore(blocked)) {
        problem = SatelliteProblem.unavailable;
      } else {
        problem = await _download(due, now, store, texts, cancel);
        // Newest download time among the groups on hand now.
        newest = null;
        for (final group in texts.keys) {
          final at = DateTime.tryParse(store.get(_fetchedKey(group)) ?? '');
          if (at != null && (newest == null || at.isAfter(newest))) {
            newest = at.toUtc();
          }
        }
      }
    }

    final parsed = parseTle(
      [for (final g in satelliteGroups) ?texts[g]].join('\n'),
    );
    if (parsed.isEmpty || newest == null) return (null, problem);
    return (SatelliteCatalog(parsed, newest), problem);
  }

  /// Downloads [due] groups in order, storing each as it arrives. Stops at the
  /// first failure and stores the wait; a cancel stops quietly.
  Future<SatelliteProblem?> _download(
    List<String> due,
    DateTime now,
    _Store store,
    Map<String, String> texts,
    CancelToken? cancel,
  ) async {
    for (final group in due) {
      final String text;
      try {
        requests++;
        text = await source.fetchGroup(group, cancel: cancel);
      } on SatelliteFeedError catch (e) {
        await store.set(_blockedKey, now.add(e.wait).toIso8601String());
        return SatelliteProblem.unavailable;
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) return null;
        await store.set(
          _blockedKey,
          now.add(const Duration(minutes: 15)).toIso8601String(),
        );
        return SatelliteProblem.unavailable;
      }
      if (parseTle(text).isEmpty) {
        await store.set(
          _blockedKey,
          now.add(satelliteRefresh).toIso8601String(),
        );
        return SatelliteProblem.unavailable;
      }
      await store.set(_tleKey(group), text);
      await store.set(_fetchedKey(group), now.toIso8601String());
      texts[group] = text;
    }
    await store.remove(_blockedKey);
    return null;
  }
}

/// One loader for the app, so its memory copy outlives a visit to the map.
final skySatelliteLoaderProvider = Provider<SatelliteCatalogLoader>(
  (ref) => SatelliteCatalogLoader(ref.read(skySatelliteSourceProvider)),
);
