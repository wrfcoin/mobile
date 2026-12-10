import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:satellite_observer/satellite_observer.dart' as so;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wrfcoin_mobile/features/sky_view/data/sky_satellites.dart';
import 'package:wrfcoin_mobile/features/sky_view/domain/sky_satellite_position.dart';
import 'package:wrfcoin_mobile/features/weather/domain/models/coarse_location.dart';

const _fixtures = 'test/features/sky_view/fixtures';
String _read(String name) => File('$_fixtures/$name').readAsStringSync();

double _azDiff(double a, double b) {
  final d = (a - b).abs() % 360;
  return math.min(d, 360 - d);
}

/// Recorded CelesTrak answers, served from memory.
class _Groups implements SatelliteSource {
  final calls = <String>[];
  Object? failWith;

  /// Fails only this group, as when the second request of a refresh fails.
  final failGroup = <String, Object>{};
  @override
  Future<String> fetchGroup(String group, {CancelToken? cancel}) async {
    calls.add(group);
    if (failWith case final e?) throw e;
    if (failGroup[group] case final e?) throw e;
    return _read('celestrak_${group}_sample.tle');
  }
}

class _Transport implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  int status = 200;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return ResponseBody.fromString(
      _read('celestrak_stations_sample.tle'),
      status,
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  final all = parseTle(
    '${_read('celestrak_stations_sample.tle')}\n'
    '${_read('celestrak_visual_sample.tle')}',
  );

  group('element sets', () {
    test('parses the recorded groups, once per satellite', () {
      final norads = all.map((s) => s.norad).toList();
      expect(norads.toSet().length, norads.length);
      expect(norads, contains('25544'));
      expect(all.length, greaterThan(150));
      expect(all.firstWhere((s) => s.norad == '25544').name, 'ISS (ZARYA)');
    });

    test('malformed sets are skipped, the rest kept', () {
      final iss = _read('celestrak_stations_sample.tle').split('\n');
      final broken = [
        'JUNK',
        '1 12345U nonsense',
        '2 99999 also nonsense',
        ...iss.take(3),
        'NAME ONLY',
        iss[1], // A line 1 without its line 2.
      ].join('\n');
      final parsed = parseTle(broken);
      expect(parsed.map((s) => s.norad), ['25544']);
      expect(parseTle(''), isEmpty);
      expect(parseTle('<html>error</html>'), isEmpty);
    });
  });

  group('positions match Skyfield', () {
    final reference = jsonDecode(_read('satellite_reference.json')) as Map;
    final cases = (reference['cases'] as List).cast<Map>();
    final byNorad = {for (final s in all) s.norad: s};
    for (final c in cases) {
      final o = (c['observer'] as List).cast<num>();
      test('${c['norad']} from ${o[0]},${o[1]} at ${c['utc']}', () {
        final cell = CoarseLocation.round(o[0].toDouble(), o[1].toDouble());
        final utc = DateTime.parse(c['utc'] as String);
        final sky = SkySatelliteSky(
          SatelliteCatalog([byNorad[c['norad']]!], utc),
          cell,
        );
        final elevation = (c['elevation'] as num).toDouble();
        final fixes = sky.at(utc);
        if (elevation < 0) {
          expect(fixes, isEmpty);
          return;
        }
        final fix = fixes.single;
        // Spotter grade: Skyfield includes nutation in its TEME conversion,
        // the Dart side uses GMST only.
        expect(fix.elevation, closeTo(elevation, 0.05));
        expect(
          _azDiff(fix.azimuth, (c['azimuth'] as num).toDouble()),
          lessThan(0.05),
        );
        expect(fix.rangeKm, closeTo((c['range_km'] as num).toDouble(), 2));
        expect(
          math.asin(fix.direction.z) * 180 / math.pi,
          closeTo(fix.elevation, 1e-9),
        );
        expect(fix.isIss, c['norad'] == '25544');
      });
    }

    test('next ISS pass matches the Skyfield culmination', () {
      final sky = SkySatelliteSky(
        SatelliteCatalog([byNorad['25544']!], DateTime.utc(2026, 12, 10)),
        CoarseLocation.round(37.8, -122.4),
      );
      final next = sky.nextPass('25544', DateTime.utc(2026, 12, 10, 14))!;
      final expected = DateTime.utc(2026, 12, 10, 14, 58, 12);
      expect(next.difference(expected).inSeconds.abs(), lessThan(30));
      expect(sky.nextPass('00000', DateTime.utc(2026, 12, 10)), isNull);
    });

    test('old element sets are left out', () {
      final iss = byNorad['25544']!;
      final cell = CoarseLocation.round(37.8, -122.4);
      final sky = SkySatelliteSky(
        SatelliteCatalog([iss], DateTime.utc(2026, 12, 10)),
        cell,
      );
      // Find, with the library itself, a moment 31-33 days past the epoch
      // when SGP4 still puts the ISS well above this horizon.
      final raw = so.SatelliteObserver(
        elements: iss.elements,
        observer: so.Observer(
          latitudeDeg: cell.latitude,
          longitudeDeg: cell.longitude,
        ),
      );
      var t = iss.elements.epoch.toUtc().add(const Duration(days: 31));
      while (raw.lookAngleAt(t).elevationDeg < 20) {
        t = t.add(const Duration(minutes: 1));
        expect(t.difference(iss.elements.epoch).inDays, lessThan(33));
      }
      expect(sky.at(t), isEmpty);
    });
  });

  group('CelesTrak client', () {
    test('asks for a group by name, TLE, no location, no credentials', () async {
      final transport = _Transport();
      final source = CelestrakSatelliteSource(
        dio: Dio()..httpClientAdapter = transport,
      );
      await source.fetchGroup('stations');
      final r = transport.requests.single;
      expect(
        r.uri.toString(),
        'https://celestrak.org/NORAD/elements/gp.php?GROUP=stations&FORMAT=TLE',
      );
      final names = r.headers.keys.map((k) => k.toLowerCase());
      expect(names, isNot(contains('authorization')));
      expect(names, isNot(contains('cookie')));
      transport.status = 403;
      await expectLater(
        source.fetchGroup('visual'),
        throwsA(isA<SatelliteFeedError>()),
      );
    });

    test('waits: 15 min after 500/503, 2 h after anything else', () {
      expect(const SatelliteFeedError(503).wait, const Duration(minutes: 15));
      expect(const SatelliteFeedError(500).wait, const Duration(minutes: 15));
      expect(const SatelliteFeedError(403).wait, const Duration(hours: 2));
      expect(const SatelliteFeedError(301).wait, const Duration(hours: 2));
    });
  });

  group('download policy', () {
    final t0 = DateTime.utc(2026, 12, 10, 12);
    late _Groups groups;
    late SatelliteCatalogLoader loader;
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      groups = _Groups();
      loader = SatelliteCatalogLoader(groups);
    });

    test('downloads both groups once, then serves the cache for 2 h', () async {
      final (first, p1) = await loader.load(t0);
      expect(groups.calls, ['stations', 'visual']);
      expect(p1, isNull);
      expect(first!.satellites.length, all.length);
      final (second, _) = await loader.load(
        t0.add(const Duration(minutes: 119)),
      );
      expect(groups.calls, hasLength(2));
      expect(second!.fetchedAt, t0);
      await loader.load(t0.add(const Duration(minutes: 121)));
      expect(groups.calls, hasLength(4));
    });

    test('a clock set back does not trust the cache', () async {
      await loader.load(t0);
      await loader.load(t0.subtract(const Duration(hours: 1)));
      expect(groups.calls, hasLength(4));
    });

    test('after a 503: stale cache, no request for 15 min', () async {
      await loader.load(t0);
      groups.failWith = const SatelliteFeedError(503);
      final later = t0.add(const Duration(hours: 3));
      final (stale, problem) = await loader.load(later);
      expect(stale!.fetchedAt, t0);
      expect(problem, SatelliteProblem.unavailable);
      final calls = groups.calls.length;
      await loader.load(later.add(const Duration(minutes: 14)));
      expect(groups.calls, hasLength(calls));
      groups.failWith = null;
      await loader.load(later.add(const Duration(minutes: 16)));
      expect(groups.calls.length, greaterThan(calls));
    });

    test('after a 403: no request for 2 h', () async {
      groups.failWith = const SatelliteFeedError(403);
      final (none, problem) = await loader.load(t0);
      expect(none, isNull);
      expect(problem, SatelliteProblem.unavailable);
      await loader.load(t0.add(const Duration(minutes: 119)));
      expect(groups.calls, hasLength(1));
    });

    test(
      'a stored wait far ahead (clock set back) lasts at most 2 h',
      () async {
        SharedPreferences.setMockInitialValues({
          'sky_view.satellite_blocked_until': DateTime.utc(2030)
              .toIso8601String(),
        });
        final (_, problem) = await loader.load(t0);
        expect(problem, SatelliteProblem.unavailable);
        expect(groups.calls, isEmpty);
        final (catalog, _) = await loader.load(
          t0.add(satelliteRefresh + const Duration(seconds: 1)),
        );
        expect(groups.calls, ['stations', 'visual']);
        expect(catalog, isNotNull);
      },
    );

    test('a failed second group keeps the first; only it is retried', () async {
      groups.failGroup['visual'] = const SatelliteFeedError(503);
      final (partial, problem) = await loader.load(t0);
      expect(groups.calls, ['stations', 'visual']);
      expect(problem, SatelliteProblem.unavailable);
      // The stations that did arrive are shown.
      expect(partial!.satellites.map((s) => s.norad), contains('25544'));
      // Within the wait: nothing at all.
      await loader.load(t0.add(const Duration(minutes: 14)));
      expect(groups.calls, hasLength(2));
      // After it: only the missing group, not stations again.
      groups.failGroup.clear();
      final (full, _) = await loader.load(t0.add(const Duration(minutes: 16)));
      expect(groups.calls, ['stations', 'visual', 'visual']);
      expect(full!.satellites.length, greaterThan(partial.satellites.length));
      // Each group then keeps its own 2 h.
      await loader.load(t0.add(const Duration(minutes: 119)));
      expect(groups.calls, hasLength(3));
      await loader.load(t0.add(const Duration(minutes: 121)));
      expect(groups.calls, ['stations', 'visual', 'visual', 'stations']);
    });

    test(
      'a refresh interrupted between groups resumes at the second',
      () async {
        groups.failGroup['visual'] = DioException(
          requestOptions: RequestOptions(),
          type: DioExceptionType.cancel,
        );
        await loader.load(t0);
        groups.failGroup.clear();
        // A fresh visit (new loader, same phone storage) a minute later.
        final again = SatelliteCatalogLoader(groups);
        await again.load(t0.add(const Duration(minutes: 1)));
        expect(groups.calls, ['stations', 'visual', 'visual']);
      },
    );

    group('without phone storage', () {
      late SatelliteCatalogLoader memoryOnly;
      setUp(() {
        memoryOnly = SatelliteCatalogLoader(
          groups,
          prefs: () async => throw StateError('no store'),
        );
      });

      test('a download still lasts 2 h', () async {
        final (first, _) = await memoryOnly.load(t0);
        expect(first, isNotNull);
        for (var m = 10; m < 120; m += 10) {
          final (c, p) = await memoryOnly.load(t0.add(Duration(minutes: m)));
          expect(c, isNotNull);
          expect(p, isNull);
        }
        expect(groups.calls, hasLength(2));
      });

      test('a failure still waits 15 min', () async {
        groups.failWith = const SatelliteFeedError(503);
        await memoryOnly.load(t0);
        await memoryOnly.load(t0.add(const Duration(minutes: 10)));
        expect(groups.calls, hasLength(1));
        await memoryOnly.load(t0.add(const Duration(minutes: 16)));
        expect(groups.calls, hasLength(2));
      });
    });

    test('a network failure also waits 15 min', () async {
      groups.failWith = DioException(
        requestOptions: RequestOptions(),
        type: DioExceptionType.connectionError,
      );
      await loader.load(t0);
      await loader.load(t0.add(const Duration(minutes: 10)));
      expect(groups.calls, hasLength(1));
    });
  });
}
