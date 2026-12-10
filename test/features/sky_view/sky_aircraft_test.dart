import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:wrfcoin_mobile/features/sky_view/data/sky_aircraft.dart';
import 'package:wrfcoin_mobile/features/sky_view/domain/sky_aircraft_position.dart';
import 'package:wrfcoin_mobile/features/sky_view/domain/sky_geodesy.dart';
import 'package:wrfcoin_mobile/features/sky_view/domain/sky_observer.dart';
import 'package:wrfcoin_mobile/features/sky_view/presentation/sky_map_painter.dart';
import 'package:wrfcoin_mobile/features/weather/domain/models/coarse_location.dart';

const _fixtures = 'test/features/sky_view/fixtures';

Object? _json(String name) =>
    jsonDecode(File('$_fixtures/$name').readAsStringSync());

/// Smallest angle between two azimuths.
double _azDiff(double a, double b) {
  final d = (a - b).abs() % 360;
  return math.min(d, 360 - d);
}

AircraftReport _plane({
  double lat = 37.8,
  double lon = -122.4,
  double feet = 30000,
  double? track,
  double? gs,
  Duration age = Duration.zero,
}) => AircraftReport(
  hex: 'fff0aa',
  callsign: 'TEST1',
  latitude: lat,
  longitude: lon,
  altitude: feet * metresPerFoot,
  geometric: true,
  track: track,
  groundSpeed: gs,
  positionAge: age,
);

void main() {
  group('WGS84 look angles', () {
    // Independent references: pymap3d geodetic2aer, see the generator script.
    final reference = _json('geodesy_reference.json')! as Map;
    for (final c in (reference['cases'] as List).cast<Map>()) {
      test('matches pymap3d: ${c['name']}', () {
        final o = (c['observer'] as List).cast<num>();
        final t = (c['target'] as List).cast<num>();
        final frame = LocalFrame.at(
          o[0].toDouble(),
          o[1].toDouble(),
          o[2].toDouble(),
        );
        final look = frame.look(
          Ecef.fromGeodetic(t[0].toDouble(), t[1].toDouble(), t[2].toDouble()),
        )!;
        final elevation = (c['elevation'] as num).toDouble();
        expect(look.elevation, closeTo(elevation, 1e-6));
        expect(look.range, closeTo((c['range'] as num).toDouble(), 1e-3));
        // Azimuth is undefined straight overhead.
        if (elevation < 89.9) {
          expect(
            _azDiff(look.azimuth, (c['azimuth'] as num).toDouble()),
            lessThan(1e-6),
          );
        }
        // The map's vector agrees with the angles.
        final d = look.direction;
        expect(d.length, closeTo(1, 1e-12));
        expect(math.asin(d.z) * 180 / math.pi, closeTo(elevation, 1e-6));
      });
    }

    test('cardinal directions from a hand-checkable observer', () {
      final frame = LocalFrame.at(0, 0, 0);
      final east = frame.look(Ecef.fromGeodetic(0, 0.1, 10000))!;
      final north = frame.look(Ecef.fromGeodetic(0.1, 0, 10000))!;
      final west = frame.look(Ecef.fromGeodetic(0, -0.1, 10000))!;
      final south = frame.look(Ecef.fromGeodetic(-0.1, 0, 10000))!;
      expect(east.azimuth, closeTo(90, 1e-9));
      expect(north.azimuth, closeTo(0, 1e-9));
      expect(west.azimuth, closeTo(270, 1e-9));
      expect(south.azimuth, closeTo(180, 1e-6));
      // 0.1° of equator is 11.132 km; 10 km up, minus a little curvature.
      expect(east.elevation, closeTo(41.9, 0.1));
      expect(east.direction.x, greaterThan(0.7));
    });

    test('the observer itself has no direction', () {
      final frame = LocalFrame.at(10, 20, 30);
      expect(frame.look(Ecef.fromGeodetic(10, 20, 30)), isNull);
    });
  });

  group('readsb parsing', () {
    final parsed = parseReadsbAircraft(_json('adsb_point_sample.json'));

    test('keeps only usable airborne positions', () {
      expect(parsed.map((p) => p.hex), ['fff001', 'fff002', 'fff007']);
    });

    test('prefers geometric altitude and converts feet', () {
      final a = parsed[0], b = parsed[1];
      expect(a.geometric, isTrue);
      expect(a.altitude, closeTo(35575 * 0.3048, 1e-9));
      expect(b.geometric, isFalse);
      expect(b.altitude, closeTo(12000 * 0.3048, 1e-9));
    });

    test('trims callsigns and drops blank ones', () {
      expect(parsed[0].callsign, 'TEST101');
      expect(parsed[2].callsign, isNull);
    });

    test('anything that is not the expected shape is empty', () {
      expect(parseReadsbAircraft(null), isEmpty);
      expect(parseReadsbAircraft('ac'), isEmpty);
      expect(parseReadsbAircraft({'ac': 'x'}), isEmpty);
      expect(
        parseReadsbAircraft({
          'ac': [1, null, 'x'],
        }),
        isEmpty,
      );
    });
  });

  group('dead reckoning', () {
    test('moves along the track at ground speed', () {
      // 360 kt due east for 10 s is 1852 m.
      final p = _plane(lat: 0, lon: 0, track: 90, gs: 360);
      final (lat, lon) = p.positionAfter(const Duration(seconds: 10))!;
      expect(lat, closeTo(0, 1e-12));
      expect(lon * math.pi / 180 * 6371008.8, closeTo(1852, 0.01));
    });

    test('stops extrapolating after 30 s and drops after 60 s', () {
      final p = _plane(lat: 0, lon: 0, track: 0, gs: 360);
      final at30 = p.positionAfter(const Duration(seconds: 30))!;
      final at50 = p.positionAfter(const Duration(seconds: 50))!;
      expect(at50.$1, at30.$1);
      expect(p.positionAfter(const Duration(seconds: 61)), isNull);
      // Age already in the report counts too.
      final old = _plane(age: const Duration(seconds: 55));
      expect(old.positionAfter(const Duration(seconds: 6)), isNull);
    });

    test('a clock running backwards draws nothing', () {
      expect(_plane().positionAfter(const Duration(seconds: -1)), isNull);
    });

    test('wraps across the antimeridian', () {
      final p = _plane(lat: 0, lon: 179.999, track: 90, gs: 500);
      final (_, lon) = p.positionAfter(const Duration(seconds: 30))!;
      expect(lon, lessThan(-179.9));
    });
  });

  group('placing aircraft', () {
    final cell = CoarseLocation.round(37.8, -122.4);
    final t0 = DateTime.utc(2027, 1, 15, 5);

    test('fixture aircraft appear where pymap3d puts them', () {
      final snapshot = AircraftSnapshot(
        t0,
        parseReadsbAircraft(_json('adsb_point_sample.json')),
      );
      final fixes = placeAircraft(snapshot, t0, cell);
      final first = fixes.firstWhere((f) => f.report.hex == 'fff001');
      // Same geometry as the "east 20 km FL350" pymap3d case, except the
      // fixture's 35575 ft geometric altitude and 0.4 s of westward travel.
      expect(first.look.azimuth, closeTo(90, 0.5));
      expect(first.look.elevation, greaterThan(25));
      expect(first.stale, isFalse);
    });

    test('below the horizon is left out, nearest first, capped', () {
      final far = _plane(lat: 45, lon: -122.4); // ~800 km: below horizon.
      final near = [
        for (var i = 0; i < maxAircraftShown + 5; i++)
          _plane(lat: 37.8 + i * 0.01),
      ];
      final fixes = placeAircraft(
        AircraftSnapshot(t0, [far, ...near.reversed]),
        t0,
        cell,
      );
      expect(fixes, hasLength(maxAircraftShown));
      for (var i = 1; i < fixes.length; i++) {
        expect(
          fixes[i].look.range,
          greaterThanOrEqualTo(fixes[i - 1].look.range),
        );
      }
      expect(fixes.first.report.latitude, 37.8);
    });

    test('marks stale and then drops old data', () {
      final snapshot = AircraftSnapshot(t0, [_plane(lat: 37.9)]);
      expect(
        placeAircraft(
          snapshot,
          t0.add(const Duration(seconds: 31)),
          cell,
        ).single.stale,
        isTrue,
      );
      expect(
        placeAircraft(snapshot, t0.add(const Duration(seconds: 61)), cell),
        isEmpty,
      );
      expect(
        placeAircraft(snapshot, t0.subtract(const Duration(seconds: 1)), cell),
        isEmpty,
      );
    });
  });

  group('precise observer', () {
    // A low plane ~2 km from the phone. References from pymap3d 3.1.0
    // geodetic2aer (independent WGS84 code, same as geodesy_reference.json):
    //   from the phone (37.8449, -122.4449, 0 m): az 38.035°, el 8.141°
    //   from the cell centre (37.8, -122.4, 0 m): az 338.377°, el 2.404°
    // The cell centre is 60° off in azimuth; the precise fix is not.
    final t0 = DateTime.utc(2027, 1, 15, 5);
    final snapshot = AircraftSnapshot(t0, [
      _plane(lat: 37.86, lon: -122.43, feet: 1000),
    ]);
    final cell = CoarseLocation.round(37.8449, -122.4449);
    const phone = PreciseObserver(37.8449, -122.4449);

    test('gives the right direction where the cell centre is far off', () {
      final exact = placeAircraft(snapshot, t0, cell, precise: phone).single;
      expect(exact.look.azimuth, closeTo(38.035375740309405, 1e-6));
      expect(exact.look.elevation, closeTo(8.141294359236507, 1e-6));
      expect(exact.look.range, closeTo(2149.8081831923023, 1e-3));
      final rough = placeAircraft(snapshot, t0, cell).single;
      expect(rough.look.azimuth, closeTo(338.3770461806582, 1e-6));
      expect(rough.look.elevation, closeTo(2.4038696306848895, 1e-6));
      expect(_azDiff(exact.look.azimuth, rough.look.azimuth), greaterThan(55));
    });

    test('a fix outside the cell (a typed location) is ignored', () {
      final elsewhere = placeAircraft(
        snapshot,
        t0,
        cell,
        precise: const PreciseObserver(38.5, -121.5),
      ).single;
      expect(elsewhere.look.azimuth, closeTo(338.3770461806582, 1e-6));
    });

    test('never prints its coordinates', () {
      expect(phone.toString(), isNot(contains('37')));
      expect(phone.toString(), isNot(contains('122')));
    });
  });

  group('labels and glyph direction', () {
    final frame = LocalFrame.at(37.8, -122.4, 0);
    SkyAircraftFix fixAt(
      double lat,
      double lon, {
      String? callsign,
      double? track,
    }) {
      final report = AircraftReport(
        hex: 'fff0bb',
        callsign: callsign,
        latitude: lat,
        longitude: lon,
        altitude: 35575 * metresPerFoot,
        geometric: true,
        track: track,
        groundSpeed: 450,
        positionAge: Duration.zero,
      );
      return SkyAircraftFix(
        report,
        frame.look(Ecef.fromGeodetic(lat, lon, report.altitude))!,
        stale: false,
      );
    }

    test('callsign or address, height to the nearest 100 ft', () {
      expect(
        skyAircraftLabel(fixAt(37.9, -122.4, callsign: 'TEST1')),
        'TEST1 35,600 ft',
      );
      expect(skyAircraftLabel(fixAt(37.9, -122.4)), 'FFF0BB 35,600 ft');
    });

    test('a plane due east flying north moves towards north on the sky', () {
      final fix = fixAt(37.8, -122.2, track: 0);
      final ahead = skyAircraftAhead(fix);
      expect(ahead.y, greaterThan(fix.look.direction.y));
      expect(ahead.length, closeTo(1, 1e-12));
      // Flying west, straight at the observer: it climbs in the sky.
      final towards = skyAircraftAhead(fixAt(37.8, -122.2, track: 270));
      expect(towards.z, greaterThan(fix.look.direction.z));
    });
  });
}
